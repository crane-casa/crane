//! Whether a compiler that stays (stay.zig) gives after each of several edits what one gives
//! that begins from nothing, part for part; and how many of the parts are others than before
//! the edit, which is what LLVM has to do again.
//!
//! It asks this program for both, as the build does: once with `--stay` and once without,
//! each of the latter with a cache of its own.
//!
//! Where the compiler makes the machine code of a Debug program itself, the one that stays patches
//! the program too (patched.zig). There the program is run after each edit, and one that was made
//! from nothing: both have to say the same.

const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const Allocator = std.mem.Allocator;

/// The parts of the small program that is edited. Most have only functions of the standard
/// library in them.
const parts = 12;

const Edit = struct {
    said: []const u8,
    main: []const u8 = main_text,
    other: []const u8 = other_text,
    /// The most parts that may differ from those before it.
    changed: usize,
    /// It does not compile.
    wrong: bool = false,
};

const main_text =
    \\const std = @import("std");
    \\const other = @import("other.zig");
    \\pub fn main() void {
    \\    const word = other.words[other.count() % other.words.len];
    \\    std.debug.print("{s} {d} {d}\n", .{ word, other.twice(u32, 21), other.least(&.{ 3, 1, 2 }) catch 0 });
    \\}
    \\
;
const other_text =
    \\const std = @import("std");
    \\pub const words = [_][]const u8{ "one", "two" };
    \\pub noinline fn count() usize {
    \\    var n: usize = 5;
    \\    std.mem.doNotOptimizeAway(&n);
    \\    return n;
    \\}
    \\pub noinline fn twice(comptime T: type, x: T) T {
    \\    return x + x;
    \\}
    \\pub noinline fn least(of: []const u32) error{Empty}!u32 {
    \\    var found: ?u32 = null;
    \\    for (of) |x| found = @min(found orelse x, x);
    \\    return found orelse error.Empty;
    \\}
    \\
;

fn changed(comptime text: []const u8, comptime from: []const u8, comptime to: []const u8) []const u8 {
    @setEvalBranchQuota(100_000);
    const at = std.mem.indexOf(u8, text, from).?;
    return text[0..at] ++ to ++ text[at + from.len ..];
}

const edits = [_]Edit{
    .{ .said = "as it is", .changed = parts },
    .{ .said = "a comment", .other = "// A line more.\n" ++ other_text, .changed = 0 },
    .{ .said = "another number in one function", .other = changed(other_text, "usize = 5", "usize = 7"), .changed = 1 },
    .{ .said = "a function that does not compile", .other = changed(other_text, "usize = 5", "usize = \"\""), .changed = 0, .wrong = true },
    .{ .said = "mended, and a function more that main calls", .main = changed(main_text, "    const word", "    other.shout();\n    const word"), .other = other_text ++ "pub noinline fn shout() void {\n    std.debug.print(\"loud\\n\", .{});\n}\n", .changed = parts / 2 },
    .{ .said = "a generic function for another type too", .main = changed(main_text, "other.twice(u32, 21)", "other.twice(u32, 21) + other.twice(u8, 4)"), .changed = parts / 2 },
    .{ .said = "a word more in a table", .other = changed(other_text, "\"two\"", "\"two\", \"three\""), .changed = parts / 2 },
    .{ .said = "as it was", .changed = parts / 2 },
};

/// `argv`: the compiler, the directory of its library and its global cache. `work`: a directory for
/// the program and the caches.
pub fn run(arena: Allocator, io: Io, tool: []const u8, work: []const u8, argv: []const []const u8) !?[]const u8 {
    try Io.Dir.cwd().createDirPath(io, work);
    const stay_in = try std.fs.path.join(arena, &.{ work, "stay" });
    defer end(arena, io, stay_in) catch {};
    const patches = builtin.cpu.arch == .x86_64 and builtin.object_format == .elf;
    var before: [parts][]const u8 = @splat("");
    for (edits, 0..) |edit, number| {
        try write(arena, io, work, "main.zig", edit.main);
        try write(arena, io, work, "other.zig", edit.other);
        const stayed = try ask(arena, io, tool, work, argv, try std.fmt.allocPrint(arena, "stayed-{d}", .{number}), stay_in, edit.wrong);
        const fresh = try ask(arena, io, tool, work, argv, try std.fmt.allocPrint(arena, "fresh-{d}", .{number}), null, edit.wrong);
        for ([_]?Made{ stayed, fresh }, [_][]const u8{ "the compiler that stays", "one from nothing" }) |made, who| {
            if ((made == null) != edit.wrong) return try std.fmt.allocPrint(arena, "after \"{s}\" {s} {s}", .{ edit.said, who, if (edit.wrong) "found no error" else "found an error" });
        }
        if (patches) {
            const patched = try says(arena, io, tool, work, argv, try std.fmt.allocPrint(arena, "patched-{d}", .{number}), stay_in);
            const whole = try says(arena, io, tool, work, argv, try std.fmt.allocPrint(arena, "whole-{d}", .{number}), null);
            if ((patched == null) != edit.wrong or (whole == null) != edit.wrong) return try std.fmt.allocPrint(arena, "after \"{s}\" the program is there where it should not be, or is not", .{edit.said});
            if (!edit.wrong and !std.mem.eql(u8, patched.?, whole.?)) return try std.fmt.allocPrint(arena, "after \"{s}\" the program that was patched says \"{s}\", and one from nothing \"{s}\"", .{ edit.said, patched.?, whole.? });
        }
        if (edit.wrong) continue;
        var others: usize = 0;
        for (stayed.?.sums, fresh.?.sums, &before, 0..) |a, b, *last, part| {
            if (!std.mem.eql(u8, a, b)) return try std.fmt.allocPrint(arena, "after \"{s}\" part {d} of the compiler that stays is not that of one from nothing", .{ edit.said, part });
            if (!std.mem.eql(u8, a, last.*)) others += 1;
            last.* = a;
        }
        if (others > edit.changed) return try std.fmt.allocPrint(arena, "after \"{s}\" {d} of {d} parts are others, and at most {d} should be", .{ edit.said, others, parts, edit.changed });
        // A part that says what it said before is neither made nor compared again (known.zig).
        if (stayed.?.made != others) return try std.fmt.allocPrint(arena, "after \"{s}\" {d} parts were made again, and {d} are others", .{ edit.said, stayed.?.made, others });
        std.debug.print("llvm_parts: {s}: {d} of {d} parts for LLVM\n", .{ edit.said, others, parts });
    }
    return null;
}

fn write(arena: Allocator, io: Io, work: []const u8, name: []const u8, text: []const u8) !void {
    // As an editor saves: the compiler looks at a file's time and size before its content.
    const path = try std.fs.path.join(arena, &.{ work, name });
    const beside = try std.mem.concat(arena, u8, &.{ path, ".new" });
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = beside, .data = text });
    try Io.Dir.rename(.cwd(), beside, .cwd(), path, io);
}

/// The parts' sums, and how many of them were written now.
const Made = struct { sums: [parts][]const u8, made: usize };

/// Null when the program did not compile. Says why, unless it is `wrong`.
fn ask(arena: Allocator, io: Io, tool: []const u8, work: []const u8, argv: []const []const u8, name: []const u8, stay_in: ?[]const u8, wrong: bool) !?Made {
    const out = try std.fs.path.join(arena, &.{ work, name });
    defer Io.Dir.cwd().deleteTree(io, out) catch {};
    try Io.Dir.cwd().createDirPath(io, out);
    var command: std.ArrayList([]const u8) = .empty;
    try command.appendSlice(arena, &.{ tool, "--least=1" });
    if (stay_in) |where| try command.append(arena, try std.mem.concat(arena, u8, &.{ "--stay=", where }));
    try command.append(arena, try std.fmt.allocPrint(arena, "--inputs={s}/inputs", .{out}));
    for (0..parts) |i| try command.appendSlice(arena, &.{
        try std.fmt.allocPrint(arena, "--part={s}/part{d}.bc", .{ out, i }),
        try std.fmt.allocPrint(arena, "--sum={s}/part{d}.sum", .{ out, i }),
    });
    // The one that stays is known by its arguments, so they are the same each time.
    const cache = try std.fs.path.join(arena, &.{ if (stay_in != null) work else out, "cache" });
    try command.appendSlice(arena, &.{ "--", argv[0], "build-exe", "-fstrip", "-Odebug", try std.fmt.allocPrint(arena, "-Mroot={s}/main.zig", .{work}), "--name", "stays", "--cache-dir", cache, "--global-cache-dir", argv[2], "--build-root", work, "--zig-lib-dir", argv[1] });
    // A file of now, by the clock of the file system.
    const now = try std.fs.path.join(arena, &.{ out, "now" });
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = now, .data = "" });
    const before = (try Io.Dir.cwd().statFile(io, now, .{})).mtime.nanoseconds;
    const ran = try std.process.run(arena, io, .{ .argv = command.items });
    if (ran.term != .exited) return error.ToolEnded;
    if (ran.term.exited != 0) {
        if (!wrong) std.debug.print("{s}", .{ran.stderr});
        return null;
    }
    var made: Made = .{ .sums = undefined, .made = 0 };
    for (&made.sums, 0..) |*sum, i| {
        sum.* = try Io.Dir.cwd().readFileAlloc(io, try std.fmt.allocPrint(arena, "{s}/part{d}.sum", .{ out, i }), arena, .limited(1024));
        made.made += @intFromBool((try Io.Dir.cwd().statFile(io, try std.fmt.allocPrint(arena, "{s}/part{d}.bc", .{ out, i }), .{})).mtime.nanoseconds >= before);
    }
    return made;
}

/// What the program says when it runs: with `stay_in` the one that is patched, else one that the
/// compiler makes from nothing. Null when it did not compile.
fn says(arena: Allocator, io: Io, tool: []const u8, work: []const u8, argv: []const []const u8, name: []const u8, stay_in: ?[]const u8) !?[]const u8 {
    const out = try std.fs.path.join(arena, &.{ work, name });
    defer Io.Dir.cwd().deleteTree(io, out) catch {};
    try Io.Dir.cwd().createDirPath(io, out);
    const program = try std.fs.path.join(arena, &.{ out, "program" });
    var command: std.ArrayList([]const u8) = .empty;
    if (stay_in) |where| try command.appendSlice(arena, &.{
        tool,
        try std.mem.concat(arena, u8, &.{ "--stay=", where }),
        try std.mem.concat(arena, u8, &.{ "--program=", program }),
        try std.fmt.allocPrint(arena, "--sum={s}/sum", .{out}),
        "--",
    });
    const cache = try std.fs.path.join(arena, &.{ if (stay_in != null) work else out, "cache" });
    try command.appendSlice(arena, &.{ argv[0], "build-exe", "-Odebug", try std.fmt.allocPrint(arena, "-Mroot={s}/main.zig", .{work}), "--name", "patched", "--cache-dir", cache, "--global-cache-dir", argv[2], "--build-root", work, "--zig-lib-dir", argv[1] });
    if (stay_in == null) try command.append(arena, try std.mem.concat(arena, u8, &.{ "-femit-bin=", program }));
    const made = try std.process.run(arena, io, .{ .argv = command.items });
    if (made.term != .exited) return error.ToolEnded;
    if (made.term.exited != 0) return null;
    const ran = try std.process.run(arena, io, .{ .argv = &.{program} });
    return try std.fmt.allocPrint(arena, "{s}{s}{f}", .{ ran.stdout, ran.stderr, ran.term });
}

/// Ends the compiler that stays.
fn end(arena: Allocator, io: Io, stay_in: []const u8) !void {
    const stay = @import("stay.zig");
    var dir = try Io.Dir.cwd().openDir(io, stay_in, .{ .iterate = true });
    defer dir.close(io);
    var it = dir.iterate();
    while (try it.next(io)) |entry| if (std.mem.endsWith(u8, entry.name, ".socket"))
        stay.finish(io, try std.fs.path.join(arena, &.{ stay_in, entry.name }));
}
