//! Which values Crane's errors have: src/base/error_order.zig, a list of their names that every
//! program of Crane's reads before all others (GitHub #2201, #1892).
//!
//!   error_order --program=<names by their values> --list=<src/base/error_order.zig> [--update]
//!   error_order --root=<file>...
//!
//! An error is a number in the code, and the compiler gives the numbers out in the order in which it
//! comes to the names. So one new name gave each of those behind it another number, and every
//! function that returns or compares one of them other code: LLVM had all of them to make again, and
//! a counted profile lost the functions whose names are made of their code.
//!
//! The names of the list have their numbers first, in its order. One that stands in no list has one
//! behind them: it costs nothing until there are many. Nobody has to keep the list up to date with a
//! change. It is made again on the day when a counted profile is recorded (docs/releasing.md), which
//! is when all those functions are counted anew anyhow.
//!
//! The order is that of the program itself (tools/llvm_parts/error_names.zig), which has those of the
//! list first: what was there keeps its place, and what is gone is left out.
//!
//! Without `--update` it says what the list lacks, and changes nothing. With `--root` it asks of each
//! root file of a program whether the list is the first that it names: behind another import it gives
//! no order any more, and nothing but a slower build would tell.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

const head =
    \\//! Crane's errors, in the order of their values. Every program of Crane's names this list before
    \\//! anything else, so that a new error elsewhere does not give the others new values, and the
    \\//! functions that say them new code (tools/error_order.zig says why and how).
    \\//!
    \\//! Nobody writes here, and a new error need not stand here: `zig build error-order -- --update`
    \\//! makes the list again when a counted profile is recorded.
    \\
    \\pub const names = error{
    \\
;
const foot = "};\n";

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const io = init.io;
    var program: ?[]const u8 = null;
    var list: ?[]const u8 = null;
    var update = false;
    var roots: usize = 0;
    var wrong: u8 = 0;
    const args = try init.minimal.args.toSlice(arena);
    for (args[1..]) |a| {
        if (std.mem.cutPrefix(u8, a, "--program=")) |path| program = path else if (std.mem.cutPrefix(u8, a, "--list=")) |path| list = path else if (std.mem.eql(u8, a, "--update")) update = true else if (std.mem.cutPrefix(u8, a, "--root=")) |path| {
            roots += 1;
            if (namesItFirst(try Io.Dir.cwd().readFileAllocOptions(io, path, arena, .limited(16 << 20), .of(u8), 0))) continue;
            std.debug.print("error-order: {s} does not name the list of errors before every other import: `comptime {{ _ = @import(\"error_order\").names; }}` stands first in a program's root file (tools/error_order.zig)\n", .{path});
            wrong = 1;
        } else return usage();
    }
    if (roots > 0) return wrong;
    const has = try namesIn(arena, try Io.Dir.cwd().readFileAlloc(io, program orelse return usage(), arena, .limited(16 << 20)));
    const path = list orelse return usage();
    const was = try Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(16 << 20));
    const listed = try listedIn(arena, was);
    const new = try without(arena, has, listed);
    const gone = try without(arena, listed, has);
    std.debug.print("error-order: the program has {d} errors, {d} of them in no list, and the list {d} that the program has not\n", .{ has.len, new.len, gone.len });
    if (!update) {
        for (new) |name| std.debug.print("  {s}\n", .{name});
        return 0;
    }
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = try write(arena, has) });
    return 0;
}

fn usage() u8 {
    std.debug.print("usage: zig build error-order [-- --update]\n", .{});
    return 2;
}

/// Whether the first import of `source` is the list.
fn namesItFirst(source: [:0]const u8) bool {
    var tokens: std.zig.Tokenizer = .init(source);
    while (true) {
        const token = tokens.next();
        if (token.tag == .eof) return false;
        if (token.tag != .builtin or !std.mem.eql(u8, source[token.loc.start..token.loc.end], "@import")) continue;
        _ = tokens.next();
        const file = tokens.next();
        return std.mem.eql(u8, source[file.loc.start..file.loc.end], "\"error_order\"");
    }
}

fn namesIn(arena: Allocator, text: []const u8) ![]const []const u8 {
    var names: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |name| try names.append(arena, name);
    return names.items;
}

/// The names of the list in `source`, as they are and not as Zig writes them.
fn listedIn(arena: Allocator, source: []const u8) ![]const []const u8 {
    const begins = std.mem.indexOf(u8, source, "error{\n") orelse return &.{};
    const ends = std.mem.indexOfPos(u8, source, begins, foot) orelse return error.ListHasNoEnd;
    var names: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.tokenizeScalar(u8, source[begins + "error{\n".len .. ends], '\n');
    while (lines.next()) |line| {
        const name = std.mem.trim(u8, line, " ,");
        try names.append(arena, if (std.mem.startsWith(u8, name, "@\"")) try std.zig.string_literal.parseAlloc(arena, name[1..]) else name);
    }
    return names.items;
}

/// Those of `names` that `others` has not.
fn without(arena: Allocator, names: []const []const u8, others: []const []const u8) ![]const []const u8 {
    var there: std.StringHashMapUnmanaged(void) = .empty;
    for (others) |name| try there.put(arena, name, {});
    var left: std.ArrayList([]const u8) = .empty;
    for (names) |name| if (!there.contains(name)) try left.append(arena, name);
    return left.items;
}

fn write(arena: Allocator, names: []const []const u8) ![]const u8 {
    var text: Io.Writer.Allocating = .init(arena);
    try text.writer.writeAll(head);
    for (names) |name| try text.writer.print("    {f},\n", .{std.zig.fmtId(name)});
    try text.writer.writeAll(foot);
    return text.written();
}

const testing = std.testing;

test "the list has the program's names in the program's order, and reads as it was written" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const names = try namesIn(arena, "OutOfMemory\nerror\nZ\nwith a space\n");
    const text = try write(arena, names);
    try testing.expect(std.mem.endsWith(u8, text, "pub const names = error{\n    OutOfMemory,\n    @\"error\",\n    Z,\n    @\"with a space\",\n};\n"));
    const again = try listedIn(arena, text);
    try testing.expectEqual(names.len, again.len);
    for (names, again) |a, b| try testing.expectEqualStrings(a, b);
    try testing.expectEqual(0, (try without(arena, names, again)).len);
    // One new error, and one that is gone.
    const now = try namesIn(arena, "OutOfMemory\nZ\nwith a space\nNew\n");
    try testing.expectEqualStrings("New", (try without(arena, now, again))[0]);
    try testing.expectEqualStrings("error", (try without(arena, again, now))[0]);
}

test "a root file that names another file first is found" {
    try testing.expect(namesItFirst("//! @import(\"std\")\ncomptime {\n    _ = @import(\"error_order\").names;\n}\nconst std = @import(\"std\");\n"));
    try testing.expect(!namesItFirst("const std = @import(\"std\");\ncomptime {\n    _ = @import(\"error_order\").names;\n}\n"));
    try testing.expect(!namesItFirst("const a = 1;\n"));
}
