//! The list of Crane's errors by their values, src/base/error_names.zig. error_order.zig beside it says
//! what it is for.
//!
//!   error_order --program=<names by their values> --list=<src/base/error_names.zig> [--update]
//!   error_order --root=<file>...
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
//! root file of a program whether its `main` has the type that gives the numbers out: without it
//! nothing but a slower build would tell.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

const head =
    \\//! Crane's errors, in the order of their values (error_order.zig).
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
            if (givesValues(try Io.Dir.cwd().readFileAllocOptions(io, path, arena, .limited(16 << 20), .of(u8), 0))) continue;
            std.debug.print("error-order: {s} has no `pub fn main(init: @import(\"error_order\").Before(std.process.Init))`, which gives Crane's errors their values (src/base/error_order.zig)\n", .{path});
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

/// Whether `main` of the program of `source` has its argument's type from error_order.zig.
fn givesValues(source: [:0]const u8) bool {
    return std.mem.indexOf(u8, source, "\npub fn main(init: @import(\"error_order\").Before(std.process.Init))") != null;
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

test "a root file whose main does not give the values is found" {
    try testing.expect(givesValues("const std = @import(\"std\");\npub fn main(init: @import(\"error_order\").Before(std.process.Init)) !void {}\n"));
    try testing.expect(!givesValues("const std = @import(\"std\");\npub fn main(init: std.process.Init) !void {}\n"));
}
