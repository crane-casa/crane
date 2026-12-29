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

pub const Standing = enum { open, closed, unknown };

/// tools/foreign_files.txt: for a name, "project:open" and so on.
pub const List = std.StringHashMapUnmanaged([]const u8);

pub fn parseList(arena: Allocator, text: []const u8) !List {
    _ = .{ arena, text };
    return .empty;
}

pub const Mention = struct { line: usize, name: []const u8, standing: Standing };

/// The files of other projects that the comments of `source` name, but those that `own` has: Crane's own files.
pub fn mentions(arena: Allocator, source: []const u8, list: *const List, own: *const std.StringHashMapUnmanaged(void)) ![]const Mention {
    _ = .{ arena, source, list, own };
    return &.{};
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
    _ = .{ arena, counts };
    return "";
}

fn parseBaseline(arena: Allocator, text: []const u8) !Counts {
    _ = .{ arena, text };
    return .empty;
}
