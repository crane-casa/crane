//! Which directories of tests a file reaches (reaches.txt), and which files are text that no program reads.

const std = @import("std");
const change_times = @import("change_times");
const cost_rows = @import("ab_dirs").cost_rows;
const written = @import("written");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Git = change_times.Git;

const table = @embedFile("reaches.txt");

/// The directories below tests/ that `path` asks for, by the first line of reaches.txt that it matches.
pub fn testsOf(arena: Allocator, path: []const u8) ![]const []const u8 {
    var lines = std.mem.tokenizeScalar(u8, table, '\n');
    while (lines.next()) |line| {
        if (line[0] == '#') continue;
        const pattern, const names = std.mem.cutScalar(u8, line, '\t') orelse continue;
        if (!cost_rows.globMatch(pattern, path)) continue;
        if (std.mem.eql(u8, names, "-")) return &.{};
        var out: std.ArrayList([]const u8) = .empty;
        if (std.mem.eql(u8, names, "=")) {
            var parts = std.mem.splitScalar(u8, path, '/');
            _ = parts.next();
            try out.append(arena, parts.next() orelse return &.{});
            return out.items;
        }
        var each = std.mem.splitScalar(u8, names, ',');
        while (each.next()) |name| try out.append(arena, name);
        return out.items;
    }
    return &.{};
}

/// Text that no program reads.
pub fn isDocument(path: []const u8) bool {
    if (std.mem.startsWith(u8, path, "docs/")) return true;
    if (!std.mem.endsWith(u8, path, ".md")) return false;
    for ([_][]const u8{ "specs/", "src/", "tests/wpt" }) |dir| if (std.mem.startsWith(u8, path, dir)) return false;
    return true;
}

/// The lists of the web tests' runs: the report and the site read them, and no check of a tree does but the tools' own.
const lists = [_][]const u8{ "tools/wpt_generation_hosts.txt", "tools/wpt_loss_dispositions.txt" };

/// A document or one of those lists: nothing that runs behind main can say anything about it.
pub fn isText(path: []const u8) bool {
    for (lists) |list| if (std.mem.eql(u8, path, list)) return true;
    return isDocument(path);
}

/// What the bindings' generator writes, below src/webidl/: thousands of files, and no test.
const generated = [_][]const u8{ "interfaces/", "typedefs/", "dictionaries/", "callbacks/", "mixins/", "namespaces/", "enums/" };

/// A file whose tests are repeated when it is new or changed. One in src/ stands beside the code. The launcher cannot repeat its own.
pub fn mayHoldTests(path: []const u8) bool {
    if (std.mem.startsWith(u8, path, "tests/wpt/") or std.mem.startsWith(u8, path, "tools/test_launcher/") or !std.mem.endsWith(u8, path, ".zig")) return false;
    if (std.mem.cutPrefix(u8, path, "src/webidl/")) |rest| for (generated) |dir| if (std.mem.startsWith(u8, rest, dir)) return false;
    return std.mem.startsWith(u8, path, "tools/") or std.mem.startsWith(u8, path, "tests/wpt_runner/") or std.mem.startsWith(u8, path, "src/") or
        (std.mem.startsWith(u8, path, "tests/") and std.mem.endsWith(u8, path, "_test.zig"));
}

/// The directories that `-Dspec=` names, by the text of build.zig.
pub fn specsOf(arena: Allocator, build: []const u8) ![]const []const u8 {
    const from = std.mem.find(u8, build, "const valid_specs = [_]") orelse return error.NoSpecs;
    const all = build[from .. std.mem.findPos(u8, build, from, "};") orelse return error.NoSpecs];
    var out: std.ArrayList([]const u8) = .empty;
    var parts = std.mem.splitScalar(u8, all, '"');
    _ = parts.next();
    while (parts.next()) |name| : (_ = parts.next()) try out.append(arena, name);
    return out.items;
}

/// A file as `commit` has it, or null when it has none. An error when git does not answer.
pub fn textAt(arena: Allocator, git: Git, commit: []const u8, path: []const u8) !?[]const u8 {
    if (try git.run(arena, &.{ "show", try std.fmt.allocPrint(arena, "{s}:{s}", .{ commit, path }) })) |text| return text;
    const there = (try git.run(arena, &.{ "ls-tree", "--name-only", commit, "--", path })) orelse return error.GitFailed;
    return if (there.len == 0) null else error.GitFailed;
}

/// The titles of the tests in the file at `path`, as `commit` has it.
pub fn titlesOf(arena: Allocator, git: Git, commit: []const u8, path: []const u8) ![]const []const u8 {
    const text = (try textAt(arena, git, commit, path)) orelse return &.{};
    return (try written.titlesOf(arena, text)).keys();
}

/// Those of `paths` that have tests at `commit`, once each.
pub fn testFiles(arena: Allocator, git: Git, commit: []const u8, paths: []const []const u8) ![]const []const u8 {
    var out: std.array_hash_map.String(void) = .empty;
    for (paths) |p| if (mayHoldTests(p) and !out.contains(p) and (try titlesOf(arena, git, commit, p)).len > 0) try out.put(arena, p, {});
    return out.keys();
}

const testing = std.testing;

test "what may hold tests: a test's file, a tool, and the code itself, but not what is generated" {
    for ([_][]const u8{ "tests/dom/a_test.zig", "tests/wpt_runner/ab.zig", "tools/x.zig", "src/picture/raster/scan.zig", "src/webidl/impls/Element.zig" }) |p| try testing.expect(mayHoldTests(p));
    for ([_][]const u8{ "tests/dom/help.zig", "tests/wpt/x_test.zig", "tools/test_launcher/main.zig", "src/webidl/interfaces/Element.zig", "src/dom/x.cpp", "build.zig" }) |p| try testing.expect(!mayHoldTests(p));
}

test "every directory of tests that reaches.txt names is one that the build knows" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const text = try Io.Dir.cwd().readFileAlloc(testing.io, "build.zig", arena, .unlimited);
    const known = try specsOf(arena, text);
    for ([_][]const u8{ "src", "tests" }) |top| {
        var dir = try Io.Dir.cwd().openDir(testing.io, top, .{ .iterate = true });
        defer dir.close(testing.io);
        var each = dir.iterate();
        while (try each.next(testing.io)) |entry| if (entry.kind == .directory) {
            for (try testsOf(arena, try std.fmt.allocPrint(arena, "{s}/{s}/x.zig", .{ top, entry.name }))) |d| {
                // The engine's own directory is its build file's to name.
                if (std.mem.eql(u8, d, "v8")) continue;
                if (for (known) |k| {
                    if (std.mem.eql(u8, k, d)) break true;
                } else false) continue;
                std.debug.print("{s}/{s}: -Dspec={s} is not known to the build\n", .{ top, entry.name, d });
                return error.UnknownDirectory;
            }
        };
    }
}
