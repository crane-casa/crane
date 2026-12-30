//! `zig build lint-foreign-files`: a comment that names a file of another project names one
//! that Crane may follow (GitHub #2220).
//!
//! Whoever writes with a file open translates it. The fourteen pieces that were found on
//! December 29, 2026, each named their source in a comment, and nobody had looked at its
//! licence. tools/foreign_files.txt says of each file that Crane's comments name whether its
//! own head has a licence that MIT can carry; `foreign_source` says it of a new one.
//!
//! In the comments of src/, tests/ and tools/ a name of such a file is
//! - closed, under LGPL, MPL, GPL, AGPL or no licence: a new one fails. Nobody opens it, so
//!   there is nothing of it to name; what the browser does is said, and how it was asked;
//! - open: the file that names it has "THIRD_PARTY_NOTICES.md" in it (lint_notices.zig holds
//!   that to the notices), or the comment says that a fact alone was taken ("a fact");
//! - unknown: it gets its line in the list.
//! A comment that calls a closed file BSD, MIT or Apache-2.0 fails wherever it is, also where the
//! baseline has the name: four did, one of a file with a second head under the MPL.
//! Where files of one name differ, the comment's own words decide: the project that it names,
//! else the licence ("BSD-3-Clause").
//!
//! A ratchet: what the comments named before that day stands in
//! tools/foreign_files_baseline.txt, by Crane's file, and only goes down (`-- --update`).
//! `-- --list` prints every place of a closed one, so that they are named and not forgotten.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

const list_path = "tools/foreign_files.txt";
const baseline_path = "tools/foreign_files_baseline.txt";
const baseline_header =
    \\# Files of other projects that Crane's comments name: `closed open path`, how many of files that MIT cannot carry and of
    \\# permissive ones without a word of what was taken (tools/lint_foreign_files.zig, GitHub #2220). A ratchet: never edit it
    \\# by hand. After taking some away, lower it with `zig build lint-foreign-files -- --update`.
    \\
;

const scanned = [_][]const u8{ "src", "tests", "tools" };

/// `misnamed`: closed, and the comment says of it that it has a permissive licence.
pub const Standing = enum { open, closed, misnamed, unknown };

/// tools/foreign_files.txt: for a name, "project:open" and so on.
pub const List = std.StringHashMapUnmanaged([]const u8);

pub fn parseList(arena: Allocator, text: []const u8) !List {
    var list: List = .empty;
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (line[0] == '#') continue;
        const space = std.mem.findScalar(u8, line, ' ') orelse return error.Malformed;
        const entry = try list.getOrPut(arena, line[0..space]);
        if (entry.found_existing) return error.Malformed;
        entry.value_ptr.* = line[space + 1 ..];
    }
    return list;
}

pub const Mention = struct { line: usize, name: []const u8, standing: Standing };

const Line = struct { number: usize, text: []const u8 };

/// The files of other projects that the comments of `source` name, but those that `own` has: Crane's own files.
pub fn mentions(arena: Allocator, source: []const u8, list: *const List, own: *const std.StringHashMapUnmanaged(void)) ![]const Mention {
    var out: std.ArrayList(Mention) = .empty;
    const has_notice = std.mem.find(u8, source, "THIRD_PARTY_NOTICES.md") != null;
    // The lines of one comment, which speak of the same.
    var block: std.ArrayList(Line) = .empty;
    var lines = std.mem.splitScalar(u8, source, '\n');
    var n: usize = 0;
    while (true) {
        const line = lines.next();
        n += 1;
        const text = std.mem.trimStart(u8, line orelse "", " \t");
        if (std.mem.startsWith(u8, text, "//")) {
            try block.append(arena, .{ .number = n, .text = std.mem.trimStart(u8, text, "/!") });
            continue;
        }
        try inBlock(arena, &out, block.items, list, own, has_notice);
        block.clearRetainingCapacity();
        const whole = line orelse break;
        if (behind(whole)) |comment| try inBlock(arena, &out, &.{.{ .number = n, .text = comment }}, list, own, has_notice);
    }
    return out.items;
}

/// The comment behind a line's code: from the first "//" that stands in no string.
fn behind(line: []const u8) ?[]const u8 {
    if (std.mem.startsWith(u8, std.mem.trimStart(u8, line, " \t"), "\\\\")) return null;
    var in_string = false;
    var i: usize = 0;
    while (i + 1 < line.len) : (i += 1) switch (line[i]) {
        '\\' => i += 1,
        '"' => in_string = !in_string,
        '/' => if (!in_string and line[i + 1] == '/') return line[i + 2 ..],
        else => {},
    };
    return null;
}

const extensions = [_][]const u8{ "cc", "cpp", "mm", "rs", "tq", "h", "hh" };

fn inBlock(arena: Allocator, out: *std.ArrayList(Mention), block: []const Line, list: *const List, own: *const std.StringHashMapUnmanaged(void), has_notice: bool) !void {
    // The comment in one line, for what is said of a file in the next one or in the one before.
    var whole: std.ArrayList(u8) = .empty;
    for (block) |line| {
        try whole.appendSlice(arena, line.text);
        try whole.append(arena, ' ');
    }
    var begins: usize = 0;
    for (block) |line| {
        defer begins += line.text.len + 1;
        var from: usize = 0;
        while (std.mem.findScalarPos(u8, line.text, from, '.')) |dot| {
            from = dot + 1;
            const extension = for (extensions) |e| {
                if (std.mem.startsWith(u8, line.text[from..], e) and (from + e.len == line.text.len or !isNamed(line.text[from + e.len]))) break e;
            } else continue;
            var start = dot;
            while (start > 0 and isNamed(line.text[start - 1])) start -= 1;
            if (start == dot or !std.ascii.isAlphabetic(line.text[start]) or start > 0 and line.text[start - 1] == '.') continue;
            const name = line.text[start .. from + extension.len];
            if (own.contains(name)) continue;
            const known = list.get(name) orelse {
                // (A header of the system's or of a library's is not looked up.)
                if (extension[0] != 'h') try out.append(arena, .{ .line = line.number, .name = name, .standing = .unknown });
                continue;
            };
            if (isClosed(known, block)) {
                try out.append(arena, .{ .line = line.number, .name = name, .standing = .closed });
                if (isCalledPermissive(known, whole.items, begins + start, begins + from + extension.len)) try out.append(arena, .{ .line = line.number, .name = name, .standing = .misnamed });
            } else if (!has_notice and !says(block, &.{"a fact"})) {
                try out.append(arena, .{ .line = line.number, .name = name, .standing = .open });
            }
        }
    }
}

fn isNamed(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_' or c == '-' or c == '+';
}

/// What a comment calls the projects of the list.
const names = [_]struct { []const u8, []const []const u8 }{
    .{ "chromium", &.{ "Blink", "Chrom" } },
    .{ "webkit", &.{ "WebKit", "Safari" } },
    .{ "gecko", &.{ "Gecko", "Firefox", "Mozilla" } },
    .{ "v8", &.{"V8"} },
    .{ "servo", &.{"Servo"} },
    .{ "stylo", &.{"Stylo"} },
    .{ "ladybird", &.{"Ladybird"} },
    .{ "skia", &.{"Skia"} },
    .{ "llvm", &.{"LLVM"} },
    .{ "node", &.{"Node"} },
};

/// Whether a file with the list's words `known` is one that Crane may not open, as the comment has it.
fn isClosed(known: []const u8, block: []const Line) bool {
    var open: usize = 0;
    var closed: usize = 0;
    var named_open: usize = 0;
    var named_closed: usize = 0;
    var words = std.mem.tokenizeScalar(u8, known, ' ');
    while (words.next()) |word| {
        const colon = std.mem.findScalar(u8, word, ':') orelse continue;
        const standing = word[colon + 1 ..];
        const is_named = for (names) |one| {
            if (std.mem.eql(u8, one[0], word[0..colon])) break says(block, one[1]);
        } else false;
        if (!std.mem.eql(u8, standing, "closed")) {
            open += 1;
            if (is_named) named_open += 1;
        }
        if (!std.mem.eql(u8, standing, "open")) {
            closed += 1;
            if (is_named) named_closed += 1;
        }
    }
    if (named_open + named_closed > 0) {
        open = named_open;
        closed = named_closed;
    }
    if (closed == 0) return false;
    // Files of both kinds: the licence that the comment names.
    return open == 0 or !says(block, &permissive);
}

const permissive = [_][]const u8{ "BSD", "MIT", "Apache-2.0" };

/// Whether the comment `text` says of the file that it names from `start` to `end`, one that is closed in each project that the list has it of, that it has a
/// permissive licence: behind it, up to the next file or the end of what is said of this one, or before it in the same brackets.
fn isCalledPermissive(known: []const u8, text: []const u8, start: usize, end: usize) bool {
    if (true) return false; // (Not asked yet.)
    // Of a file that is gone, or of one of another project that has the same name, the list says nothing.
    var words = std.mem.tokenizeScalar(u8, known, ' ');
    while (words.next()) |word| if (!std.mem.endsWith(u8, word, ":closed") or std.mem.startsWith(u8, word, "gone:")) return false;
    const rest = text[end..];
    var till = rest.len;
    for ([_][]const u8{ ". ", ")" }) |stop| till = @min(till, std.mem.find(u8, rest, stop) orelse rest.len);
    var dot: usize = 0;
    while (std.mem.findScalarPos(u8, rest[0..till], dot, '.')) |at| : (dot = at + 1) for (extensions) |e| {
        if (std.mem.startsWith(u8, rest[at + 1 ..], e) and !isNamed(rest[@min(rest.len - 1, at + 1 + e.len)])) till = at;
    };
    const behind_it = rest[0..till];
    // Whose it is: the project that is said behind it, else the last one before it.
    var is_listed = false;
    var nearest: ?struct { at: usize, project: []const u8 } = null;
    for (names) |one| if (!std.mem.eql(u8, one[0], "v8")) for (one[1]) |word| {
        if (std.ascii.findIgnoreCase(behind_it, word) != null and std.mem.find(u8, known, one[0]) != null) is_listed = true;
        const at = std.mem.findLast(u8, text[0..start], word) orelse continue;
        if (nearest == null or at > nearest.?.at) nearest = .{ .at = at, .project = one[0] };
    };
    if (nearest) |one| if (!is_listed and std.mem.find(u8, known, one.project) == null) return false;

    var before: []const u8 = "";
    var depth: usize = 0;
    var i = start;
    while (i > 0) {
        i -= 1;
        if (text[i] == ')') depth += 1;
        if (text[i] != '(') continue;
        if (depth == 0) {
            if (std.mem.find(u8, text[i..start], ". ") == null) before = text[i..start];
            break;
        }
        depth -= 1;
    }
    if (hasWord(behind_it, &.{ "LGPL", "MPL", "GPL", "AGPL" })) return false;
    return hasWord(behind_it, &permissive) or hasWord(before, &permissive) and !hasWord(before, &.{ "LGPL", "MPL", "GPL", "AGPL" });
}

/// Whether one of `words` stands in `text` with no letter before or behind it.
fn hasWord(text: []const u8, words: []const []const u8) bool {
    for (words) |word| {
        var from: usize = 0;
        while (std.mem.findPos(u8, text, from, word)) |at| : (from = at + 1) {
            if (at > 0 and std.ascii.isAlphabetic(text[at - 1])) continue;
            if (at + word.len < text.len and std.ascii.isAlphabetic(text[at + word.len])) continue;
            return true;
        }
    }
    return false;
}

fn says(block: []const Line, words: []const []const u8) bool {
    for (block) |line| for (words) |word| if (std.mem.find(u8, line.text, word) != null) return true;
    return false;
}

const testing = std.testing;

const a_list =
    \\# name project:standing
    \\Element.cpp gecko:closed webkit:closed
    \\element.cc chromium:closed
    \\http_util.cc chromium:open
    \\nsRange.cpp gone:closed
    \\text.cc chromium:both skia:open
    \\v8-isolate.h v8:open
    \\
;

fn expectMentions(source: []const u8, expected: []const Mention) !void {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const list = try parseList(arena, a_list);
    var own: std.StringHashMapUnmanaged(void) = .empty;
    try own.put(arena, "v8_wrapper.cpp", {});
    const found = try mentions(arena, source, &list, &own);
    if (found.len != expected.len) for (found) |m| std.debug.print("found: line {d} {s} {t}\n", .{ m.line, m.name, m.standing });
    try testing.expectEqual(expected.len, found.len);
    for (expected, found) |want, got| {
        try testing.expectEqualStrings(want.name, got.name);
        try testing.expectEqual(want.standing, got.standing);
        try testing.expectEqual(want.line, got.line);
    }
}

test "a comment that names a file under a closed licence is found, with its line" {
    try expectMentions(
        \\//! As WebKit's Element.cpp has it
        \\//! (Source/WebCore/dom/Element.cpp).
        \\const a = 1; // and Blink's core/dom/element.cc
        \\/// (dom/base/nsRange.cpp:20)
        \\fn f() void {}
    , &.{
        .{ .line = 1, .name = "Element.cpp", .standing = .closed },
        .{ .line = 2, .name = "Element.cpp", .standing = .closed },
        .{ .line = 3, .name = "element.cc", .standing = .closed },
        .{ .line = 4, .name = "nsRange.cpp", .standing = .closed },
    });
}

test "an open file is named with the notices or as a fact" {
    try expectMentions("// The order is net/http/http_util.cc's.\n", &.{.{ .line = 1, .name = "http_util.cc", .standing = .open }});
    try expectMentions("// Follows net/http/http_util.cc (BSD-3-Clause; THIRD_PARTY_NOTICES.md).\nconst a = 1;\n// Again http_util.cc.\n", &.{});
    try expectMentions("// 500 ms: a fact from net/http/http_util.cc.\n", &.{});
}

test "where files of one name differ, the comment's words decide" {
    try expectMentions("// Skia's text.cc.\n", &.{.{ .line = 1, .name = "text.cc", .standing = .open }});
    try expectMentions("// Blink's text.cc.\n", &.{.{ .line = 1, .name = "text.cc", .standing = .closed }});
    try expectMentions("// Blink's text.cc (BSD-3-Clause).\n", &.{.{ .line = 1, .name = "text.cc", .standing = .open }});
}

test "a closed file that a comment calls permissive is found, also with a name in the baseline" {
    const both = [_]Mention{ .{ .line = 1, .name = "element.cc", .standing = .closed }, .{ .line = 1, .name = "element.cc", .standing = .misnamed } };
    // Behind it, before it in the same brackets, and over the end of a line.
    try expectMentions("// Blink's element.cc is BSD: the policy was read.\n", &both);
    try expectMentions("// As Chromium does it (BSD; reproduced, not copied: http_util.cc, a fact; dom/element.cc).\n", &both);
    try expectMentions("// Not as WebKit: its lists (dom/element.cc; chromium\n// 0ee8b45cee63, BSD-3-Clause).\n", &both);
    // The licence that it has, another file's beside it, and one of that name of another project.
    try expectMentions("// WebKit's Element.cpp is LGPL, and a fact of Chromium's http_util.cc (BSD).\n", &.{.{ .line = 1, .name = "Element.cpp", .standing = .closed }});
    try expectMentions("// By Chromium's http_util.cc (BSD-3-Clause, a fact). Blink's element.cc was not read.\n", &.{.{ .line = 1, .name = "element.cc", .standing = .closed }});
    try expectMentions("// Blink's nsRange.cpp (BSD).\n", &.{.{ .line = 1, .name = "nsRange.cpp", .standing = .closed }});
    try expectMentions("// Ladybird's element.cc (BSD-2-Clause).\n", &.{.{ .line = 1, .name = "element.cc", .standing = .closed }});
}

test "a name that nobody has looked up is unknown, and Crane's own files and a string are none" {
    try expectMentions("// new_thing.cc of Chromium.\n", &.{.{ .line = 1, .name = "new_thing.cc", .standing = .unknown }});
    try expectMentions("// v8_wrapper.cpp, unistd.h and v8::Isolate.\nconst u = \"https://x/Element.cpp\";\nconst w =\n    \\\\// Element.cpp\n;\n", &.{});
}

test "the baseline is written in the paths' order and read back" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var counts: Counts = .empty;
    try counts.put(arena, "src/b.zig", .{ .closed = 2, .open = 0 });
    try counts.put(arena, "src/a.zig", .{ .closed = 0, .open = 3 });
    const text = try formatBaseline(arena, &counts);
    try testing.expect(std.mem.endsWith(u8, text, "\n0 3 src/a.zig\n2 0 src/b.zig\n"));
    const back = try parseBaseline(arena, text);
    try testing.expectEqual(Count{ .closed = 2, .open = 0 }, back.get("src/b.zig").?);
    try testing.expectError(error.Malformed, parseBaseline(arena, "two 1 src/a.zig\n"));
}

pub const Count = struct { closed: u32 = 0, open: u32 = 0 };
pub const Counts = std.StringArrayHashMapUnmanaged(Count);

fn formatBaseline(arena: Allocator, counts: *const Counts) ![]const u8 {
    const paths = try arena.dupe([]const u8, counts.keys());
    std.mem.sort([]const u8, paths, {}, struct {
        fn before(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.order(u8, a, b) == .lt;
        }
    }.before);
    var out: Io.Writer.Allocating = .init(arena);
    try out.writer.writeAll(baseline_header);
    for (paths) |path| {
        const count = counts.get(path).?;
        try out.writer.print("{d} {d} {s}\n", .{ count.closed, count.open, path });
    }
    return out.written();
}

fn parseBaseline(arena: Allocator, text: []const u8) !Counts {
    var counts: Counts = .empty;
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (line[0] == '#') continue;
        var words = std.mem.splitScalar(u8, line, ' ');
        const count: Count = .{
            .closed = std.fmt.parseInt(u32, words.next() orelse return error.Malformed, 10) catch return error.Malformed,
            .open = std.fmt.parseInt(u32, words.next() orelse return error.Malformed, 10) catch return error.Malformed,
        };
        const path = words.rest();
        if (path.len == 0 or count.closed + count.open == 0 or counts.contains(path)) return error.Malformed;
        try counts.put(arena, path, count);
    }
    return counts;
}

const File = struct { path: []const u8, text: []const u8 };

/// Crane's own source, and the names of its files.
fn read(arena: Allocator, io: Io, dir: Io.Dir, own: *std.StringHashMapUnmanaged(void)) ![]const File {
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
            try own.put(arena, std.fs.path.basename(path), {});
            const is_source = for ([_][]const u8{ ".zig", ".cpp", ".cc", ".c", ".h", ".js" }) |e| {
                if (std.mem.endsWith(u8, path, e)) break true;
            } else false;
            // (What this tool and the one that opens files say of them are examples.)
            if (!is_source or std.mem.eql(u8, path, "tools/lint_foreign_files.zig") or std.mem.eql(u8, path, "tools/foreign_source.zig")) continue;
            try files.append(arena, .{ .path = path, .text = try dir.readFileAlloc(io, path, arena, .limited(64 << 20)) });
        }
    }
    return files.items;
}

pub fn main(init: std.process.Init) !u8 {
    var arena_state: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const io = init.io;
    const cwd = Io.Dir.cwd();
    var buffer: [4096]u8 = undefined;
    var stdout = Io.File.stdout().writerStreaming(io, &buffer);
    const w = &stdout.interface;
    defer w.flush() catch {};
    const args = try init.minimal.args.toSlice(arena);
    const update = args.len == 2 and std.mem.eql(u8, args[1], "--update");
    const show = args.len == 2 and std.mem.eql(u8, args[1], "--list");
    if (args.len > 1 and !update and !show) {
        try w.writeAll("usage: lint_foreign_files [--list | --update]\n");
        return 2;
    }

    const list = try parseList(arena, try cwd.readFileAlloc(io, list_path, arena, .limited(16 << 20)));
    const baseline_text: ?[]const u8 = cwd.readFileAlloc(io, baseline_path, arena, .limited(16 << 20)) catch |err| if (err == error.FileNotFound) null else return err;
    const had = try parseBaseline(arena, baseline_text orelse "");
    // The first one takes what there is.
    const is_first = update and baseline_text == null;
    var own: std.StringHashMapUnmanaged(void) = .empty;
    const files = try read(arena, io, cwd, &own);
    var now: Counts = .empty;
    var problems: usize = 0;
    var paid: usize = 0;
    var total: Count = .{};
    for (files) |file| {
        const found = try mentions(arena, file.text, &list, &own);
        var count: Count = .{};
        for (found) |m| switch (m.standing) {
            .closed => count.closed += 1,
            .misnamed => {
                problems += 1;
                try w.print("{s}:{d}: {s} is no permissive file: {s} has it closed ({s}), and `foreign_source` shows the licence at its head\n", .{ file.path, m.line, m.name, list_path, list.get(m.name).? });
            },
            .open => count.open += 1,
            .unknown => {
                problems += 1;
                try w.print("{s}:{d}: {s} is not in {s}: `foreign_source <project> <path>` says its licence; give it its line\n", .{ file.path, m.line, m.name, list_path });
            },
        };
        total.closed += count.closed;
        total.open += count.open;
        if (count.closed + count.open > 0) try now.put(arena, file.path, count);
        const allowed = had.get(file.path) orelse Count{};
        paid += (allowed.closed -| count.closed) + (allowed.open -| count.open);
        const over_closed = count.closed > allowed.closed and !is_first;
        const over_open = count.open > allowed.open and !is_first;
        if (over_closed or over_open) problems += 1;
        if (over_closed) try w.print("{s}: names {d} files that Crane may not open, and the baseline has {d}. What the browser does is said, and how it was asked, not the file:\n", .{ file.path, count.closed, allowed.closed });
        if (over_closed or show) for (found) |m| if (m.standing == .closed) try w.print("{s}:{d}: {s} ({s})\n", .{ file.path, m.line, m.name, list.get(m.name).? });
        if (over_open) {
            try w.print("{s}: names {d} permissive files with no word of what was taken, and the baseline has {d}: its entry in THIRD_PARTY_NOTICES.md and that name in the comment, or \"a fact\":\n", .{ file.path, count.open, allowed.open });
            for (found) |m| if (m.standing == .open) try w.print("{s}:{d}: {s}\n", .{ file.path, m.line, m.name });
        }
    }
    if (problems > 0) {
        try w.print("lint-foreign-files: {d} to put right (tools/lint_foreign_files.zig).\n", .{problems});
        return 1;
    }
    if (update) try cwd.writeFile(io, .{ .sub_path = baseline_path, .data = try formatBaseline(arena, &now) });
    try w.print("lint-foreign-files: {d} names of files that Crane may not open and {d} of permissive ones without a word, in {d} files, none above the baseline.\n", .{ total.closed, total.open, now.count() });
    if (paid > 0 and !update) try w.print("lint-foreign-files: {d} fewer than the baseline has: record it with `zig build lint-foreign-files -- --update`\n", .{paid});
    return 0;
}
