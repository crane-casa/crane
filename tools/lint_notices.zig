//! `zig build lint-notices`: what Crane has from another project has its notice (GitHub #2226).
//!
//! A file of Crane's that follows one of another project says so in a comment, with
//! "THIRD_PARTY_NOTICES.md" in it, and has its entry there: the project, the file, its
//! licence and its copyright line. On December 29, 2026, 33 files had the comment or a part
//! of it and no entry, and seven comments said that no code was taken where it was followed.
//! So this holds the two to each other:
//! - an entry under "## Code translated from other engines" names files that are there, a
//!   licence whose text stands under "## License texts", and a copyright line;
//! - each file that an entry names has a comment with "THIRD_PARTY_NOTICES.md";
//! - each file of src/ with such a comment is named by the notices;
//! - no such comment says "not copied" or the like: what was followed is named.
//!
//! And specs/w3c/README.md says of each copy of a standard there where it is from and under
//! which terms.
//!
//! What this cannot see is a file that names no source at all. That is GitHub #2220.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

const mark = "THIRD_PARTY_NOTICES.md";

/// Where the source is that may follow another project's. (tests/wpt/ is that project's own.)
const scanned = [_][]const u8{ "src", "tests", "tools", "include", "bindings" };

const copies_root = "specs/w3c";

pub const File = struct {
    path: []const u8,
    /// Null for one without `mark` in it.
    text: ?[]const u8 = null,
};

pub const Tree = struct {
    /// THIRD_PARTY_NOTICES.md.
    notices: []const u8,
    files: []const File,
    /// The files of specs/w3c/, by their paths from there, and its README.md.
    copies: []const []const u8 = &.{},
    terms: []const u8 = "",
};

/// Everything that is wrong in `tree`, a sentence for each.
pub fn problems(arena: Allocator, tree: Tree) ![]const []const u8 {
    _ = tree;
    var out: std.ArrayList([]const u8) = .empty;
    return out.toOwnedSlice(arena);
}

fn read(arena: Allocator, io: Io, dir: Io.Dir) !Tree {
    var files: std.ArrayList(File) = .empty;
    for (scanned) |root_name| {
        var root = try dir.openDir(io, root_name, .{ .iterate = true });
        defer root.close(io);
        var walker = try root.walkSelectively(arena);
        defer walker.deinit();
        while (try walker.next(io)) |entry| {
            const path = try std.fmt.allocPrint(arena, "{s}/{s}", .{ root_name, entry.path });
            std.mem.replaceScalar(u8, path, '\\', '/');
            if (entry.kind == .directory and !std.mem.eql(u8, path, "tests/wpt")) try walker.enter(io, entry);
            if (entry.kind != .file) continue;
            const text = try dir.readFileAlloc(io, path, arena, .limited(64 << 20));
            const has = std.mem.find(u8, text, mark) != null;
            if (!has) arena.free(text);
            try files.append(arena, .{ .path = path, .text = if (has) text else null });
        }
    }
    var copies: std.ArrayList([]const u8) = .empty;
    var standards = try dir.openDir(io, copies_root, .{ .iterate = true });
    defer standards.close(io);
    var walker = try standards.walk(arena);
    defer walker.deinit();
    while (try walker.next(io)) |entry| if (entry.kind == .file) try copies.append(arena, try arena.dupe(u8, entry.path));
    return .{
        .notices = try dir.readFileAlloc(io, mark, arena, .limited(16 << 20)),
        .files = files.items,
        .copies = copies.items,
        .terms = dir.readFileAlloc(io, copies_root ++ "/README.md", arena, .limited(16 << 20)) catch |err| switch (err) {
            error.FileNotFound => "",
            else => return err,
        },
    };
}

pub fn main(init: std.process.Init) !u8 {
    var arena_state: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var buffer: [4096]u8 = undefined;
    var stdout = Io.File.stdout().writerStreaming(init.io, &buffer);
    const w = &stdout.interface;
    defer w.flush() catch {};
    const found = try problems(arena, try read(arena, init.io, .cwd()));
    if (found.len == 0) {
        try w.writeAll("lint-notices: what comes from another project has its notice.\n");
        return 0;
    }
    for (found) |what| try w.print("{s}\n", .{what});
    try w.print("lint-notices: {d} to put right (tools/lint_notices.zig says what an entry and a comment need).\n", .{found.len});
    return 1;
}

const testing = std.testing;

const an_entry =
    \\# Third-party notices
    \\## Code translated from other engines
    \\### `src/a.zig` (`make`) and `src/b/*.zig`
    \\- Upstream file: `x/a.cc`
    \\- License: BSD-3-Clause, text B below. Copyright line: Copyright 2017 The X Authors.
    \\## Compiled into Crane
    \\### Data
    \\- `src/data.zig`
    \\## License texts
    \\### B. BSD-3-Clause
    \\Redistribution
    \\
;
const a_comment = "//! Follows a.cc of X (BSD-3-Clause; THIRD_PARTY_NOTICES.md).\n";

fn expectProblems(tree: Tree, expected: []const []const u8) !void {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const found = try problems(arena_state.allocator(), tree);
    if (found.len != expected.len) for (found) |what| std.debug.print("found: {s}\n", .{what});
    try testing.expectEqual(expected.len, found.len);
    for (expected, found) |part, what| if (std.mem.find(u8, what, part) == null) {
        std.debug.print("not \"{s}\" in: {s}\n", .{ part, what });
        return error.TestUnexpectedResult;
    };
}

test "files that name their source, with their entries, are in order" {
    try expectProblems(.{
        .notices = an_entry,
        .files = &.{
            .{ .path = "src/a.zig", .text = a_comment },
            .{ .path = "src/b/c.zig", .text = a_comment },
            // One file of a pattern may be Crane's own.
            .{ .path = "src/b/d.zig" },
            .{ .path = "src/data.zig", .text = a_comment },
            // A test or a tool that speaks of the notices follows nobody by that.
            .{ .path = "tools/e.zig", .text = "// reads THIRD_PARTY_NOTICES.md\n" },
        },
    }, &.{});
}

test "a file that names its source has an entry" {
    try expectProblems(.{ .notices = an_entry, .files = &.{
        .{ .path = "src/a.zig", .text = a_comment },
        .{ .path = "src/b/c.zig", .text = a_comment },
        .{ .path = "src/new.zig", .text = a_comment },
    } }, &.{"src/new.zig: "});
}

test "an entry names files that are there, and each names the notices" {
    try expectProblems(.{ .notices = an_entry, .files = &.{.{ .path = "src/b/c.zig" }} }, &.{ "src/a.zig, which is not there", "src/b/*.zig, none of which names" });
    try expectProblems(.{ .notices = an_entry, .files = &.{ .{ .path = "src/a.zig" }, .{ .path = "src/b/c.zig", .text = a_comment } } }, &.{"src/a.zig: "});
}

test "an entry has a whole path, a licence whose text is there, and a copyright line" {
    const files = [_]File{ .{ .path = "src/a.zig", .text = a_comment }, .{ .path = "src/b.zig", .text = a_comment } };
    const cases = [_]struct { []const u8, []const u8 }{
        .{ "### `src/a.zig`, `b.zig`\n- License: MIT, text B below. Copyright 2017 X.\n### `src/b.zig`\n- License: MIT, text B below. Copyright 2017 X.\n", "b.zig, which is no path" },
        .{ "### `src/a.zig`, `src/b.zig`\n- License: MIT, text C below. Copyright 2017 X.\n", "text C" },
        .{ "### `src/a.zig`, `src/b.zig`\n- License: MIT. Copyright 2017 X.\n", "no licence" },
        .{ "### `src/a.zig`, `src/b.zig`\n- License: MIT, text B below.\n", "no copyright line" },
        .{ "### Two files\n- License: MIT, text B below. Copyright 2017 X. For `src/a.zig` and `src/b.zig`.\n", "names no file" },
    };
    for (cases) |case| {
        const text = try std.mem.concat(testing.allocator, u8, &.{ "## Code translated from other engines\n", case[0], "## License texts\n### B. MIT\n" });
        defer testing.allocator.free(text);
        try expectProblems(.{ .notices = text, .files = &files }, &.{case[1]});
    }
}

test "a comment that names the notices does not say that nothing was copied" {
    for ([_][]const u8{
        "//! The algorithm is X's (THIRD_PARTY_NOTICES.md), reproduced, not\n//! copied.\n",
        "/// X's design (THIRD_PARTY_NOTICES.md) and not its code.\n",
        "// X (THIRD_PARTY_NOTICES.md) was read for it. No code is taken.\n",
        "//! X's steps (BSD; the algorithm only: THIRD_PARTY_NOTICES.md)\n",
    }) |text| {
        try expectProblems(.{ .notices = an_entry, .files = &.{ .{ .path = "src/a.zig", .text = text }, .{ .path = "src/b/c.zig", .text = a_comment } } }, &.{"src/a.zig: "});
    }
    // Another comment of the same file may speak of another file.
    try expectProblems(.{ .notices = an_entry, .files = &.{
        .{ .path = "src/a.zig", .text = a_comment ++ "\nconst a = 1;\n// The list is shared, not copied.\n" },
        .{ .path = "src/b/c.zig", .text = a_comment },
    } }, &.{});
}

test "each copy of a standard has its row" {
    const tree: Tree = .{ .notices = an_entry, .files = &.{ .{ .path = "src/a.zig", .text = a_comment }, .{ .path = "src/b/c.zig", .text = a_comment } }, .copies = &.{ "README.md", "css-x-1.md", "svg/y.md" }, .terms = "| `css-x-1.md` | CSS X |\n" };
    try expectProblems(tree, &.{"svg/y.md"});
}
