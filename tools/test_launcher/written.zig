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
const glob = @import("filter.zig").glob;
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

/// Where `test ` stands in a text, one after the other. The build asks each file of a directory for it, in an unoptimized program: so many
/// letters are looked at at a time.
const Words = struct {
    text: []const u8,
    at: usize = 0,

    const word = "test ";
    const wide = 64;

    fn next(self: *Words) ?usize {
        while (self.at + wide + word.len <= self.text.len) : (self.at += wide) {
            var here: @Vector(wide, bool) = @splat(true);
            inline for (word, 0..) |letter, n| here &= @as(@Vector(wide, u8), self.text[self.at + n ..][0..wide].*) == @as(@Vector(wide, u8), @splat(letter));
            const bits: u64 = @bitCast(here);
            if (bits == 0) continue;
            const found = self.at + @ctz(bits);
            self.at = found + 1;
            return found;
        }
        while (self.at + word.len <= self.text.len) {
            self.at += 1;
            if (std.mem.eql(u8, self.text[self.at - 1 ..][0..word.len], word)) return self.at - 1;
        }
        return null;
    }
};

/// The titles of the tests in the source `text`.
pub fn titlesOf(arena: Allocator, text: []const u8) !std.array_hash_map.String(bool) {
    var titles: std.array_hash_map.String(bool) = .empty;
    var words: Words = .{ .text = text };
    while (words.next()) |at| {
        const quote = at + Words.word.len;
        if ((at > 0 and text[at - 1] != '\n') or quote == text.len or text[quote] != '"') continue;
        var from = quote + 1;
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

/// What a source says of the names of its tests, for who asks before there is a program (build.zig `canHaveTest`).
pub const Said = struct {
    titles: []const []const u8,
    /// How many have no title: a number is the last of their names.
    unnamed: usize,
    /// Whether it has others: one in a structure has that one's name before its title, and one that is called as a
    /// declaration has that one's.
    others: bool,
    text: []const u8,

    /// `text` is kept.
    pub fn of(arena: Allocator, text: []const u8) !Said {
        var said: Said = .{ .titles = (try titlesOf(arena, text)).keys(), .unnamed = 0, .others = false, .text = text };
        var words: Words = .{ .text = text };
        while (words.next()) |at| {
            const before = std.mem.trimEnd(u8, text[0..at], " ");
            if (before.len > 0 and before[before.len - 1] != '\n') continue;
            const then = if (at + Words.word.len < text.len) text[at + Words.word.len] else '\n';
            if (then == '{') said.unnamed += 1;
            if (before.len < at or (then != '{' and then != '"')) said.others = true;
        }
        return said;
    }

    /// Whether `pattern` (filter.zig) may match one of them. `begin`: what their names begin with, `dir.file.`.
    pub fn mayMatch(said: Said, arena: Allocator, pattern: []const u8, begin: []const u8) !bool {
        if (begin.len > 0 or hasWords(pattern, begin, said.text)) return true;
        for (0..said.unnamed) |n| if (glob(pattern, try std.fmt.allocPrint(arena, "{s}test_{d}", .{ begin, n }))) return true;
        for (said.titles) |title| if (glob(pattern, try std.mem.concat(arena, u8, &.{ begin, mark[1..], title }))) return true;
        return false;
    }
};

/// Those of `names`, a program's tests, that no file in `directory` says to be there: -Dtest-filter would not make the program for them.
pub fn unsaid(arena: Allocator, io: Io, directory: []const u8, names: []const []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var known: std.StringHashMapUnmanaged(?Said) = .empty;
    for (names) |name| {
        const is_said = for (name, 0..) |c, at| {
            if (c != '.' or at == 0) continue;
            const file = try known.getOrPut(arena, name[0..at]);
            if (!file.found_existing) {
                const path = try std.fmt.allocPrint(arena, "{s}/{s}.zig", .{ directory, name[0..at] });
                // (A name that begins with a point is that of a hidden file.)
                std.mem.replaceScalar(u8, path[directory.len + 2 ..][0 .. at - 1], '.', std.fs.path.sep);
                file.value_ptr.* = if (Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(1 << 26))) |text| try .of(arena, text) else |err| switch (err) {
                    error.FileNotFound, error.NotDir, error.NameTooLong => null,
                    else => |other| return other,
                };
            }
            if (file.value_ptr.*) |said| if (try said.mayMatch(arena, name, name[0 .. at + 1])) break true;
        } else false;
        if (!is_said) try out.append(arena, name);
    }
    return out.items;
}

/// Whether each word of `pattern`, as its points and stars part them, stands somewhere in the source `text` or in
/// what the names of its tests begin with: no test of it has a name without them.
fn hasWords(pattern: []const u8, begin: []const u8, text: []const u8) bool {
    var words = std.mem.tokenizeAny(u8, pattern, "*.");
    return while (words.next()) |word| {
        // (A title has these in another way in the source, and any letter may have one.)
        if (std.mem.findAny(u8, word, "\"\\\n\t") != null) continue;
        if (std.mem.find(u8, begin, word) == null and std.mem.find(u8, text, word) == null and std.mem.find(u8, "decltest", word) == null and !std.mem.startsWith(u8, word, "test_")) break std.mem.find(u8, text, "\\x") != null or std.mem.find(u8, text, "\\u{") != null;
    } else true;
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

test "a source says whether a pattern may match one of its tests" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const text = "const x = 1; // removes\ntest \"says \\\"two\\\"\" {}\ntest {}\ntest four {}\n\nconst Inner = struct {\n    test \"a child\" {}\n};\n";
    for ([_][]const u8{ "*two*", "nav.b.test.says \"two\"", "*b.test_0", "*four", "*.decltest.*", "*Inner*", "*a child", "nav.b*" }) |pattern| try testing.expect(try (try Said.of(arena, text)).mayMatch(arena, pattern, "nav.b."));
    for ([_][]const u8{ "*three*", "*b.testing*", "other*", "*a boy*" }) |pattern| try testing.expect(!try (try Said.of(arena, text)).mayMatch(arena, pattern, "nav.b."));
    try testing.expect(!try (try Said.of(arena, "const x = 1; // removes\ntest \"one\" {}\n")).mayMatch(arena, "*removes*", "nav.b."));
    try testing.expect(!try (try Said.of(arena, "test {}\ntest \"one\" {}\n")).mayMatch(arena, "*test_1", "nav.b."));
}

test "each place of a word is found, however long the text is" {
    var text: [200]u8 = @splat('t');
    for (0..text.len - 4) |at| {
        @memset(&text, 't');
        @memcpy(text[at..][0..5], "test ");
        for ([_][]const u8{ &text, text[0 .. at + 5] }) |all| {
            var words: Words = .{ .text = all };
            try testing.expectEqual(at, words.next());
            try testing.expectEqual(null, words.next());
        }
    }
}

test "the words of a pattern stand in the file, whichever way a title writes them" {
    const text = "test \"one \\\"two\\\"\" {}\n";
    try testing.expect(hasWords("*one \"two\"*", "a.", text));
    try testing.expect(hasWords("a.test.one*", "a.", text));
    try testing.expect(hasWords("*a.test_0", "a.", "test {}\n"));
    try testing.expect(!hasWords("*three*", "a.", text));
    try testing.expect(hasWords("*three*", "a.", "test \"\\x74hree\" {}\n"));
}

test "a name that no file says to be there is found" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(testing.io, "test");
    try tmp.dir.writeFile(testing.io, .{ .sub_path = ".all.zig", .data = "test {}\n" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "test/a.zig", .data = "test \"one. a * and more\" {}\nconst Inner = struct {\n    test \"two\" {}\n};\n" });
    const names = [_][]const u8{ ".all.test_0", "test.a.test.one. a * and more", "test.a.Inner.test.two", "test.a.test.three", ".all.test_1", "b.test.one" };
    try testing.expectEqualDeep(@as([]const []const u8, names[3..]), try unsaid(arena, testing.io, try tmp.dir.realPathFileAlloc(testing.io, ".", arena), &names));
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
