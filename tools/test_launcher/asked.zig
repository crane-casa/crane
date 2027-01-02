//! Which tests asked for the setting of a suite's second run (GitHub #2662).
//!
//! tests/devtools runs twice: with every page in the browser's process, and
//! with a process for each page (build.zig `addPageProcessesRun`). A test
//! reads which in one place, the test runner's `pagesHaveProcesses`, which
//! says so to the launcher. One that never asks does the same both times, so
//! its second run shows what its first one showed. The first run leaves a note
//! of who asked (`--asked-note`), and the second leaves out whoever passed and
//! did not (`--asked-of`).
//!
//! The note is of one program, one seed and one list of tests. Where it is of
//! others, or not whole, all run.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;

/// What the first run says of a test. Everything but `same` runs again.
pub const Word = enum {
    /// It passed, and never asked.
    same,
    asked,
    /// It did not pass, or not at once.
    other,
};

/// What a note is of.
pub const Of = struct {
    /// The digest of the program's bytes.
    program: u64,
    seed: u64,
    names: []const []const u8,
};

pub fn write(w: *Io.Writer, of: Of, words: []const Word) Io.Writer.Error!void {
    std.debug.assert(words.len == of.names.len);
    try writeHead(w, of);
    for (of.names, words) |name, word| try w.print("{t} {s}\n", .{ word, name });
    try writeEnd(w, of);
}

fn writeHead(w: *Io.Writer, of: Of) Io.Writer.Error!void {
    try w.print("who asked: program 0x{x}, seed 0x{x}, {d} tests\n", .{ of.program, of.seed, of.names.len });
}

fn writeEnd(w: *Io.Writer, of: Of) Io.Writer.Error!void {
    try w.print("that is all {d}\n", .{of.names.len});
}

pub const Read = union(enum) {
    /// By the index of a test.
    words: []const Word,
    /// Why it says nothing of this run.
    no: []const u8,
};

/// What the note `text` says of a run of `of`.
pub fn read(arena: Allocator, text: []const u8, of: Of) Allocator.Error!Read {
    var head: Io.Writer.Allocating = .init(arena);
    writeHead(&head.writer, of) catch return error.OutOfMemory;
    var rest = std.mem.cutPrefix(u8, text, head.written()) orelse return .{ .no = "it is of another program, another seed or another list of tests" };
    const words = try arena.alloc(Word, of.names.len);
    for (of.names, words) |name, *word| {
        const space = std.mem.findScalar(u8, rest, ' ') orelse return .{ .no = "it is cut short" };
        word.* = std.meta.stringToEnum(Word, rest[0..space]) orelse return .{ .no = "it has a word that none has" };
        rest = std.mem.cutPrefix(u8, rest[space + 1 ..], name) orelse return .{ .no = "it is cut short, or has another test there" };
        rest = std.mem.cutPrefix(u8, rest, "\n") orelse return .{ .no = "it is cut short, or has another test there" };
    }
    var end: Io.Writer.Allocating = .init(arena);
    writeEnd(&end.writer, of) catch return error.OutOfMemory;
    if (!std.mem.eql(u8, rest, end.written())) return .{ .no = "it is cut short, or has more than it may" };
    return .{ .words = words };
}

const testing = std.testing;

const three = [_][]const u8{ "a_test.test.one", "a_test.test.one and more", "b_test.test.two\nlines" };

fn written(arena: Allocator, of: Of, words: []const Word) ![]const u8 {
    var w: Io.Writer.Allocating = .init(arena);
    try write(&w.writer, of, words);
    return w.written();
}

test "a note says of each test what it was told" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const of: Of = .{ .program = 0xabc, .seed = 7, .names = &three };
    const words = [_]Word{ .same, .asked, .other };
    const got = try read(arena.allocator(), try written(arena.allocator(), of, &words), of);
    try testing.expectEqualSlices(Word, &words, got.words);
}

test "a note of another program, another seed or another list of tests says nothing" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const of: Of = .{ .program = 0xabc, .seed = 7, .names = &three };
    const text = try written(a, of, &.{ .same, .same, .same });
    for ([_]Of{
        .{ .program = 0xabd, .seed = 7, .names = &three },
        .{ .program = 0xabc, .seed = 8, .names = &three },
        .{ .program = 0xabc, .seed = 7, .names = three[0..2] },
        .{ .program = 0xabc, .seed = 7, .names = &.{ three[1], three[0], three[2] } },
        .{ .program = 0xabc, .seed = 7, .names = &.{ three[0], three[1], "b_test.test.three" } },
    }) |other| try testing.expect(try read(a, text, other) == .no);
}

test "a note that is cut short at any byte, or has one more, says nothing" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const of: Of = .{ .program = 0xabc, .seed = 7, .names = &three };
    const text = try written(a, of, &.{ .same, .asked, .same });
    for (0..text.len) |end| {
        errdefer std.debug.print("cut at {d}\n", .{end});
        try testing.expect(try read(a, text[0..end], of) == .no);
    }
    try testing.expect(try read(a, try std.mem.concat(a, u8, &.{ text, "\n" }), of) == .no);
    try testing.expect(try read(a, text, of) == .words);
}
