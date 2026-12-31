//! The tests of a program beside those that its files have, for one that a compiler that stays has
//! changed (build.zig's -Dstay; GitHub #2036).
//!
//! Zig 0.17.1 keeps a test in such a program that was taken out of its file, or has another title
//! now, and all those of a file that was deleted. They are no answer, and are not run. And a program that lacks a test which its files have
//! was made of something else than those files: it would say that all is well of what did not run.
//! So it is not run at all.
//!
//! The name of a test is the path of its file from the root's directory, with dots, then `.test.` and
//! its title. A file is one of the program's when the program has a test of it, or when the root
//! takes it for its tests (`_ = @import("<file>.zig");`). The tests of a file are those that begin a
//! line: no other one of this repository has a title.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

pub const Found = struct {
    /// Whether each of the program's tests is one that its file has no more.
    left: []const bool,
    /// The names of the tests that the files have and the program has not.
    lacking: []const []const u8,
};

const mark = ".test.";

/// `names`: the program's tests. `root`: its root file.
pub fn look(arena: Allocator, io: Io, root: []const u8, names: []const []const u8) !Found {
    var files: Files = .{ .arena = arena, .io = io, .directory = std.fs.path.dirname(root) orelse "." };
    const left = try arena.alloc(bool, names.len);
    for (names, left) |name, *gone| {
        // One without a title is known by its number: nothing is said of it.
        gone.* = std.mem.find(u8, name, mark) != null;
        // A directory may be called `test` too.
        var from: usize = 0;
        while (std.mem.findPos(u8, name, from, mark)) |at| : (from = at + 1) {
            const file = try files.of(name[0..at]) orelse continue;
            if (file.titles.getPtr(name[at + mark.len ..])) |runs| {
                runs.* = true;
                gone.* = false;
            }
            break;
        }
    }
    const text = Io.Dir.cwd().readFileAlloc(io, root, arena, .limited(1 << 26)) catch |err| if (err == error.FileNotFound) "" else return err;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        const rest = std.mem.cutPrefix(u8, std.mem.trimStart(u8, line, " "), "_ = @import(\"") orelse continue;
        const path, const end = std.mem.cutScalar(u8, rest, '"') orelse continue;
        if (!std.mem.startsWith(u8, end, ");") or !std.mem.endsWith(u8, path, ".zig") or std.mem.startsWith(u8, path, "..")) continue;
        const name = try arena.dupe(u8, path[0 .. path.len - ".zig".len]);
        std.mem.replaceScalar(u8, name, '/', '.');
        _ = try files.of(name);
    }
    var lacking: std.ArrayList([]const u8) = .empty;
    for (files.read.values()) |file| for (file.titles.keys(), file.titles.values()) |title, runs| {
        if (!runs) try lacking.append(arena, try std.mem.concat(arena, u8, &.{ file.name, mark, title }));
    };
    return .{ .left = left, .lacking = lacking.items };
}

const File = struct {
    name: []const u8,
    /// Whether the program has it.
    titles: std.array_hash_map.String(bool),
};

const Files = struct {
    arena: Allocator,
    io: Io,
    directory: []const u8,
    /// By what stands before the title in a name; the tests of one file stand together.
    known: std.StringHashMapUnmanaged(?usize) = .empty,
    /// By the path.
    read: std.array_hash_map.String(File) = .empty,

    /// The file of which `name` names a test: all of it is the path, or the names of the structures
    /// that the test stands in follow. Null when there is none.
    fn of(self: *Files, name: []const u8) !?*File {
        const known = try self.known.getOrPut(self.arena, name);
        if (!known.found_existing) known.value_ptr.* = try self.find(name);
        return &self.read.values()[known.value_ptr.* orelse return null];
    }

    fn find(self: *Files, name: []const u8) !?usize {
        var path = name;
        while (true) {
            if (try self.fileAt(path)) |index| return index;
            path = path[0 .. std.mem.findScalarLast(u8, path, '.') orelse return null];
        }
    }

    fn fileAt(self: *Files, name: []const u8) !?usize {
        const below = try std.mem.concat(self.arena, u8, &.{ name, ".zig" });
        std.mem.replaceScalar(u8, below[0..name.len], '.', '/');
        const path = try std.fs.path.join(self.arena, &.{ self.directory, below });
        if (self.read.getIndex(path)) |index| return index;
        const text = Io.Dir.cwd().readFileAlloc(self.io, path, self.arena, .limited(1 << 26)) catch |err| switch (err) {
            error.FileNotFound, error.NotDir => return null,
            else => |other| return other,
        };
        try self.read.put(self.arena, path, .{ .name = name, .titles = try titlesOf(self.arena, text) });
        return self.read.count() - 1;
    }
};

/// The titles of the tests in the source `text`.
pub fn titlesOf(arena: Allocator, text: []const u8) !std.array_hash_map.String(bool) {
    var titles: std.array_hash_map.String(bool) = .empty;
    const begin = "test \"";
    var from: usize = 0;
    while (std.mem.findPos(u8, text, from, begin)) |at| {
        const quote = at + begin.len - 1;
        from = quote + 1;
        if (at > 0 and text[at - 1] != '\n') continue;
        while (from < text.len and text[from] != '"' and text[from] != '\n') from += if (text[from] == '\\') 2 else 1;
        if (from >= text.len or text[from] != '"') continue;
        from += 1;
        const title = std.zig.string_literal.parseAlloc(arena, text[quote..from]) catch |err| switch (err) {
            error.InvalidLiteral => continue,
            error.OutOfMemory => return error.OutOfMemory,
        };
        try titles.put(arena, title, false);
    }
    return titles;
}

/// What names a test by its title in a list on a command line, where a title could not stand.
pub fn idOf(title: []const u8) u32 {
    return @truncate(std.hash.Wyhash.hash(0, title));
}

/// Whether `ids`, numbers of `idOf` in hexadecimal with commas between, or "none", has the test that the
/// program calls `name`. One without a title counts as named, and all of them where the list is none.
pub fn isTouched(ids: []const u8, name: []const u8) bool {
    if (std.mem.eql(u8, ids, "none")) return std.mem.find(u8, name, mark) == null;
    const at = std.mem.find(u8, name, mark) orelse return true;
    var each = std.mem.splitScalar(u8, ids, ',');
    while (each.next()) |id| if ((std.fmt.parseUnsigned(u32, id, 16) catch return true) == idOf(name[at + mark.len ..])) return true;
    return false;
}

/// A test of a file, and the lines from its first to its last one, from 1.
pub const Place = struct { title: []const u8, first: usize, last: usize };

/// The tests with a title in the source `text`, in its order. A test ends where the formatter puts its end: with its
/// first line, or with the next line that begins with a brace.
pub fn placesOf(arena: Allocator, text: []const u8) ![]const Place {
    var out: std.ArrayList(Place) = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    var number: usize = 0;
    var open = false;
    while (lines.next()) |line| {
        number += 1;
        if (open and std.mem.startsWith(u8, line, "}")) {
            out.items[out.items.len - 1].last = number;
            open = false;
        }
        if (!std.mem.startsWith(u8, line, "test \"")) continue;
        const titles = try titlesOf(arena, line);
        if (titles.count() == 0) continue;
        try out.append(arena, .{ .title = titles.keys()[0], .first = number, .last = number });
        open = !std.mem.endsWith(u8, line, "}");
    }
    return out.items;
}

const testing = std.testing;

fn written(files: []const [2][]const u8, names: []const []const u8, arena: Allocator) !Found {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    for (files) |file| {
        if (std.fs.path.dirname(file[0])) |directory| try tmp.dir.createDirPath(io, directory);
        try tmp.dir.writeFile(io, .{ .sub_path = file[0], .data = file[1] });
    }
    return look(arena, io, try std.fs.path.join(arena, &.{ try tmp.dir.realPathFileAlloc(io, ".", arena), files[0][0] }), names);
}

test "a test that its file has no more is found, and one that the program lacks" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const files = [_][2][]const u8{
        .{ ".all_tests.zig", "test {\n    _ = @import(\"a_test.zig\");\n    _ = @import(\"nav/b_test.zig\");\n    _ = @import(\"c_test.zig\");\n    _ = @import(\"runner\");\n}\n" },
        .{ "a_test.zig", "const x = 1;\ntest \"one\" {}\n\ntest \"says \\\"two\\\"\" {}\n// test \"not this\" {}\n" },
        .{ "nav/b_test.zig", "test \"three\" {}\ntest four {}\ntest {}\n" },
        .{ "c_test.zig", "test \"five\" {}\n" },
        .{ "d_test.zig", "test \"not taken by the root\" {}\n" },
    };
    const all = [_][]const u8{ "a_test.test.one", "a_test.test.says \"two\"", "nav.b_test.test.three", "nav.b_test.decltest.four", "nav.b_test.test_0", "c_test.test.five" };
    const right = try written(&files, &all, arena);
    try testing.expectEqualSlices(bool, &@as([6]bool, @splat(false)), right.left);
    try testing.expectEqual(@as(usize, 0), right.lacking.len);
    // One has another title now, the file of one is deleted, and of a third file the program has no test.
    const wrong = try written(&files, &.{ "a_test.test.one", "a_test.test.says two", "nav.b_test.test.three", "nav.gone_test.test.six" }, arena);
    try testing.expectEqualSlices(bool, &.{ false, true, false, true }, wrong.left);
    try testing.expectEqual(@as(usize, 2), wrong.lacking.len);
    try testing.expectEqualStrings("a_test.test.says \"two\"", wrong.lacking[0]);
    try testing.expectEqualStrings("c_test.test.five", wrong.lacking[1]);
}

test "a directory may be called test, and a test may stand in a structure" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const found = try written(&.{ .{ "root.zig", "test \"of the root\" {}\n" }, .{ "test/a.zig", "test \"one\" {}\n" }, .{ "b.zig", "test \"two\" {}\n" } }, &.{ "root.test.of the root", "test.a.test.one", "b.Inner.test.two", "b.Inner.test.three" }, arena);
    try testing.expectEqualSlices(bool, &.{ false, false, false, true }, found.left);
    try testing.expectEqual(@as(usize, 0), found.lacking.len);
}

test "a test is found by the number of its title, and one that has none counts as named" {
    var buf: [32]u8 = undefined;
    const ids = try std.fmt.bufPrint(&buf, "{x},{x:0>8}", .{ idOf("one"), idOf("says \"two\", twice") });
    try testing.expect(isTouched(ids, "nav.b_test.test.one"));
    try testing.expect(isTouched(ids, "a_test.test.says \"two\", twice"));
    try testing.expect(!isTouched(ids, "a_test.test.three"));
    try testing.expect(isTouched(ids, "a_test.test_0"));
    try testing.expect(!isTouched("none", "a_test.test.one") and isTouched("none", "a_test.test_0"));
    // What is no list leaves nothing out.
    try testing.expect(isTouched("{touched}", "a_test.test.three"));
}

test "a test's lines are those from its title to the brace that ends it" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const places = try placesOf(arena_state.allocator(), "const x = 1;\ntest \"one\" {}\n\ntest \"two\" {\n    if (x) {\n    }\n}\n// test \"no\" {}\nfn y() void {\n}\ntest {\n}\ntest \"three\" {\n    y();\n}\n");
    try testing.expectEqual(3, places.len);
    try testing.expectEqualDeep(Place{ .title = "one", .first = 2, .last = 2 }, places[0]);
    try testing.expectEqualDeep(Place{ .title = "two", .first = 4, .last = 7 }, places[1]);
    try testing.expectEqualDeep(Place{ .title = "three", .first = 13, .last = 15 }, places[2]);
}
