//! Whether a compiler that stays (stay.zig) gives after each of several edits what one gives
//! that begins from nothing, part for part; and how many of the parts are others than before
//! the edit, which is what LLVM has to do again.
//!
//! It asks this program for both, as the build does: once with `--stay` and once without,
//! each of the latter with a cache of its own.
//!
//! And whether a program that the compiler has in its cache already comes out the same, down to
//! the paths in its debug information.
//!
//! Where the compiler makes the machine code of a Debug program itself, the one that stays patches
//! the program too (patched.zig). There the program is run after each edit, and one that was made
//! from nothing: both have to say the same. It is linked with two libraries of which it needs nothing.
//! They have a member that is the same, and it asks for what nobody has (libraries.zig).

const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const clock = @import("main.zig").clock;

/// The parts of the small program that is edited. Most have only functions of the standard
/// library in them.
const parts = 12;

const unused_text =
    \\extern fn nobody_has_this() void;
    \\export fn nobody_calls_this() void {
    \\    nobody_has_this();
    \\}
    \\
;

const unused = [_][]const u8{ "libunused.a", "libtwin.a" };

/// Said, or each compiler asks the core that it runs on, and a machine may have two kinds of them.
const cpu = "baseline";

const Edit = struct {
    said: []const u8,
    main: []const u8 = main_text,
    other: []const u8 = other_text,
    /// What the build itself makes, each time where its sum says (settled.zig).
    options: []const u8 = "one place",
    /// The most parts that may differ from those before it.
    changed: usize,
    /// It does not compile.
    wrong: bool = false,
    /// A type has another layout than before it, so the compiler begins from nothing (layouts.zig).
    anew: bool = false,
};

const main_text =
    \\const std = @import("std");
    \\const other = @import("other.zig");
    \\const options = @import("options");
    \\pub fn main() void {
    \\    std.debug.print("{s}\n", .{options.path()});
    \\    const word = other.words[other.count() % other.words.len];
    \\    std.debug.print("{s} {d} {d}\n", .{ word, other.twice(u32, 21), other.least(&.{ 3, 1, 2 }) catch 0 });
    \\    std.debug.print("{s}\n", .{other.told(other.count())});
    \\    for (0..3) |n| std.debug.print("{t}\n", .{other.next(n) orelse continue});
    \\    std.debug.print("{d}\n", .{other.visits()});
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
    \\const Pair = struct { a: u16, b: u32 = 3 };
    \\var pair: Pair = .{ .a = 4 };
    \\const Kind = enum(u8) { low, even, high };
    \\fn kindOf(n: usize) Kind {
    \\    return switch (n) {
    \\        0, 1, 2 => .low,
    \\        4, 6, 8, 10 => .even,
    \\        else => .high,
    \\    };
    \\}
    \\var text: [64]u8 = undefined;
    \\pub noinline fn told(n: usize) []const u8 {
    \\    pair.b += @intCast(n);
    \\    return std.fmt.bufPrint(&text, "{t} {d} {d} {d:.1}", .{ kindOf(n), pair.a + pair.b, @src().line, scale }) catch "";
    \\}
    \\const scale: f64 = 1.5;
    \\const Item = struct { a: u64 = 1, b: u64 = 2, c: u8 = 3 };
    \\const room = 4;
    \\const Next = union(enum) { item: Item, few: [room]u64, ended, overrun };
    \\pub noinline fn next(n: usize) ?Next {
    \\    return switch (n) {
    \\        0 => .ended,
    \\        1 => .overrun,
    \\        else => null,
    \\    };
    \\}
    \\noinline fn visit(comptime by: fn (u32) u32, of: []const u32) u32 {
    \\    const Walk = struct {
    \\        sum: u32 = 0,
    \\        noinline fn each(self: *@This(), x: u32) void {
    \\            self.sum +%= by(x);
    \\        }
    \\    };
    \\    var walk: Walk = .{};
    \\    for (of) |x| walk.each(x);
    \\    return walk.sum;
    \\}
    \\fn double(x: u32) u32 {
    \\    return 2 * x;
    \\}
    \\fn square(x: u32) u32 {
    \\    return x * x;
    \\}
    \\pub fn visits() u32 {
    \\    return visit(double, &.{ 1, 2, 3 }) + 100 * visit(square, &.{ 1, 2, 3 });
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
    .{ .said = "a comment at the end", .other = other_text ++ "// A line more.\n", .changed = 0 },
    .{ .said = "another number in one function", .other = changed(other_text, "usize = 5", "usize = 7"), .changed = 1 },
    .{ .said = "a function that does not compile", .other = changed(other_text, "usize = 5", "usize = \"\""), .changed = 0, .wrong = true },
    .{ .said = "mended, and a function more that main calls", .main = changed(main_text, "    const word", "    other.shout();\n    const word"), .other = other_text ++ "pub noinline fn shout() void {\n    std.debug.print(\"loud\\n\", .{});\n}\n", .changed = parts / 2 },
    .{ .said = "a generic function for another type too", .main = changed(main_text, "other.twice(u32, 21)", "other.twice(u32, 21) + other.twice(u8, 4)"), .changed = parts / 2 },
    .{ .said = "a word more in a table", .other = changed(other_text, "\"two\"", "\"two\", \"three\""), .changed = parts / 2 },
    .{ .said = "as it was", .changed = parts / 2 },
    .{ .said = "a function that says its line, one line further down", .other = "\n" ++ other_text, .changed = parts / 2 },
    .{ .said = "another first value of a variable", .other = changed(other_text, ".{ .a = 4 }", ".{ .a = 5 }"), .changed = parts / 2 },
    .{ .said = "a member more in a structure", .other = changed(other_text, "b: u32 = 3 }", "b: u32 = 3, c: u64 = 1 }"), .changed = parts / 2 },
    .{ .said = "a member more in a structure that a union holds", .other = changed(other_text, "c: u8 = 3 }", "c: u8 = 3, d: [4]u64 = @splat(0) }"), .changed = parts / 2, .anew = true },
    .{ .said = "a union whose largest member is a smaller one", .other = changed(other_text, "few: [room]u64", "few: []const u64"), .changed = parts / 2, .anew = true },
    .{ .said = "as it was before", .changed = parts / 2, .anew = true },
    .{ .said = "a constant that says how long the largest member is", .other = changed(other_text, "room = 4", "room = 1"), .changed = parts / 2, .anew = true },
    .{ .said = "and as it was before", .changed = parts / 2, .anew = true },
    .{ .said = "another number behind the point", .other = changed(other_text, "f64 = 1.5", "f64 = 2.5"), .changed = parts / 2 },
    .{ .said = "a function that may be copied into its callers", .other = changed(other_text, "pub noinline fn count", "pub fn count"), .changed = parts / 2 },
    .{ .said = "one that is called as C calls", .other = changed(other_text, "fn kindOf(n: usize) Kind {", "fn kindOf(n: usize) callconv(.c) Kind {"), .changed = parts / 2 },
    .{ .said = "another way through a switch", .other = changed(other_text, "0, 1, 2 => .low", "0, 1, 2, 5 => .low"), .changed = parts / 2 },
    .{ .said = "a line more in a generic function with a structure in it, of which there are two", .other = changed(other_text, "    var walk: Walk = .{};", "    var walk: Walk = .{};\n    std.mem.doNotOptimizeAway(&walk);"), .changed = parts / 2 },
    .{ .said = "another name of an enumeration's", .other = changed(changed(other_text, "even, high", "even, tall"), "else => .high", "else => .tall"), .changed = parts / 2 },
    .{ .said = "a module that the build made anew", .options = "another place", .changed = parts / 2 },
    .{ .said = "and all as it was", .changed = parts / 2 },
};

/// `argv`: the compiler, the directory of its library and its global cache. `work`: a directory for
/// the program and the caches. `said`: a line for each edit that came out right.
pub fn run(arena: Allocator, io: Io, tool: []const u8, work: []const u8, argv: []const []const u8, said: *std.ArrayList(u8)) !?[]const u8 {
    // A run that was ended, or whose answer the cache has lost, leaves its files here: what they say of compilers that ended is not of this one.
    try Io.Dir.cwd().deleteTree(io, work);
    try Io.Dir.cwd().createDirPath(io, work);
    const stay_in = try std.fs.path.join(arena, &.{ work, "stay" });
    defer end(arena, io, stay_in) catch {};
    const patches = builtin.cpu.arch == .x86_64 and builtin.object_format == .elf;
    if (patches) try makeUnused(arena, io, work, argv);
    var before: [parts][]const u8 = @splat("");
    var compilers: usize = 0;
    for (edits, 0..) |edit, number| {
        try write(arena, io, work, "main.zig", edit.main);
        try write(arena, io, work, "other.zig", edit.other);
        const options = try makeOptions(arena, io, work, edit.options);
        try nextTick(arena, io, work);
        const stayed = try ask(arena, io, tool, work, options, argv, try std.fmt.allocPrint(arena, "stayed-{d}", .{number}), .{ .stay_in = stay_in, .wrong = edit.wrong });
        const fresh = try ask(arena, io, tool, work, options, argv, try std.fmt.allocPrint(arena, "fresh-{d}", .{number}), .{ .wrong = edit.wrong });
        for ([_]?Made{ stayed, fresh }, [_][]const u8{ "the compiler that stays", "one from nothing" }) |made, who| {
            if ((made == null) != edit.wrong) return try std.fmt.allocPrint(arena, "after \"{s}\" {s} {s}", .{ edit.said, who, if (edit.wrong) "found no error" else "found an error" });
        }
        if (patches) {
            const patched = try says(arena, io, tool, work, options, argv, try std.fmt.allocPrint(arena, "patched-{d}", .{number}), stay_in);
            const whole = try says(arena, io, tool, work, options, argv, try std.fmt.allocPrint(arena, "whole-{d}", .{number}), null);
            if ((patched == null) != edit.wrong or (whole == null) != edit.wrong) return try std.fmt.allocPrint(arena, "after \"{s}\" the program is there where it should not be, or is not", .{edit.said});
            if (!edit.wrong and !std.mem.eql(u8, patched.?.text, whole.?.text)) return try std.fmt.allocPrint(arena, "after \"{s}\" the program that was patched says \"{s}\", and one from nothing \"{s}\"", .{ edit.said, patched.?.text, whole.?.text });
            if (!edit.wrong and (patched.?.anew != null) != edit.anew) return try beganOrNot(arena, edit, patched.?.anew);
        }
        if (!edit.wrong and (stayed.?.anew != null) != edit.anew) return try beganOrNot(arena, edit, stayed.?.anew);
        // Each edit is told to the compilers that the first one left behind.
        const there = try compilersIn(io, stay_in);
        if (number == 0) compilers = there;
        if (there != compilers or there == 0) return try std.fmt.allocPrint(arena, "after \"{s}\" {d} compilers have been begun, and {d} after the first", .{ edit.said, there, compilers });
        if (edit.wrong) {
            try forget(arena, io, work, number);
            continue;
        }
        var others: usize = 0;
        for (stayed.?.sums, fresh.?.sums, &before, 0..) |a, b, *last, part| {
            if (!std.mem.eql(u8, a, b)) return try std.fmt.allocPrint(arena, "after \"{s}\" part {d} of the compiler that stays is not that of one from nothing: {s}/{{stayed,fresh}}-{d}/part{d}.bc", .{ edit.said, part, work, number, part });
            if (!std.mem.eql(u8, a, last.*)) others += 1;
            last.* = a;
        }
        if (others > edit.changed) return try std.fmt.allocPrint(arena, "after \"{s}\" {d} of {d} parts are others, and at most {d} should be", .{ edit.said, others, parts, edit.changed });
        // A part that says what it said before is neither made nor compared again (known.zig).
        if (stayed.?.made != others) return try std.fmt.allocPrint(arena, "after \"{s}\" {d} parts were made again, and {d} are others", .{ edit.said, stayed.?.made, others });
        try said.print(arena, "llvm_parts: {s}: {d} of {d} parts for LLVM\n", .{ edit.said, others, parts });
        try forget(arena, io, work, number);
    }
    if (try endsItself(arena, io, tool, work, argv, patches, said)) |fault| return fault;
    return twice(arena, io, tool, work, argv, said);
}

/// A compiler that ends in the middle of its work, as one does by a fault of its own: who asked has the
/// program all the same. One that ends at an edit is followed by another, and nobody hears of it. Where
/// each one ends that makes the machine code itself, the other linker has the program, and a line says so.
fn endsItself(arena: Allocator, io: Io, tool: []const u8, work: []const u8, argv: []const []const u8, patches: bool, said: *std.ArrayList(u8)) !?[]const u8 {
    const stay_in = try std.fs.path.join(arena, &.{ work, "ends" });
    try Io.Dir.cwd().createDirPath(io, stay_in);
    defer end(arena, io, stay_in) catch {};
    const pid = try std.fs.path.join(arena, &.{ stay_in, "pid" });
    const always = try std.fs.path.join(arena, &.{ stay_in, "always" });
    // It is the compiler, but for one that is to stay: that says which process it is, and ends at once where it is told to.
    const compiler = try std.fs.path.join(arena, &.{ stay_in, "zig" });
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = compiler, .flags = .{ .permissions = .executable_file }, .data = try std.fmt.allocPrint(arena,
        \\#!/bin/sh
        \\if grep -q -e -fincremental "${{2#@}}" 2> /dev/null; then
        \\  echo $$ > {s}
        \\  if [ -e {s} ]; then kill -SEGV $$; fi
        \\fi
        \\exec {s} "$@"
        \\
    , .{ pid, always, argv[0] }) });
    const own = [_][]const u8{ compiler, argv[1], argv[2] };
    const options = try makeOptions(arena, io, work, "one place");
    try write(arena, io, work, "main.zig", main_text);
    const cases = comptime [_]struct { said: []const u8, other: []const u8, ends: enum { no, at_an_edit, always }, ended: [2]usize }{
        // (How many ends are noted by then: without a program that is patched, and with one.)
        .{ .said = "one that goes on", .other = other_text, .ends = .no, .ended = .{ 0, 0 } },
        .{ .said = "one that ended at an edit", .other = changed(other_text, "usize = 5", "usize = 7"), .ends = .at_an_edit, .ended = .{ 1, 1 } },
        .{ .said = "one that ends whenever it begins", .other = changed(other_text, "usize = 5", "usize = 8"), .ends = .always, .ended = .{ 2, 3 } },
    };
    for (cases, 0..) |case, number| {
        try write(arena, io, work, "other.zig", case.other);
        try nextTick(arena, io, work);
        if (case.ends == .always) try Io.Dir.cwd().writeFile(io, .{ .sub_path = always, .data = "" });
        // (Where LLVM makes the parts none has been begun behind the one that ended.)
        if (case.ends != .no) std.posix.kill(try std.fmt.parseInt(std.posix.pid_t, std.mem.trim(u8, try Io.Dir.cwd().readFileAlloc(io, pid, arena, .limited(64)), "\n"), 10), .SEGV) catch |err| if (err != error.ProcessNotFound) return err;
        if (patches) {
            const patched = try says(arena, io, tool, work, options, &own, try std.fmt.allocPrint(arena, "ends-patched-{d}", .{number}), stay_in) orelse return try std.fmt.allocPrint(arena, "{s}: no program", .{case.said});
            const whole = (try says(arena, io, tool, work, options, argv, try std.fmt.allocPrint(arena, "ends-whole-{d}", .{number}), null)).?;
            if (!std.mem.eql(u8, patched.text, whole.text)) return try std.fmt.allocPrint(arena, "{s}: the program says \"{s}\", and one from nothing \"{s}\"", .{ case.said, patched.text, whole.text });
            // (The first is linked twice, and says that.)
            if (case.ends == .at_an_edit and patched.words.len != 0) return try std.fmt.allocPrint(arena, "{s}: who waits hears of it: {s}", .{ case.said, patched.words });
            if (case.ends == .always and (std.mem.count(u8, patched.words, "\n") != 1 or std.mem.indexOf(u8, patched.words, "the other linker makes it") == null)) return try std.fmt.allocPrint(arena, "{s}: who waits does not hear in one line that it was made from nothing: {s}", .{ case.said, patched.words });
        } else {
            const stayed = try ask(arena, io, tool, work, options, &own, try std.fmt.allocPrint(arena, "ends-stayed-{d}", .{number}), .{ .stay_in = stay_in }) orelse return try std.fmt.allocPrint(arena, "{s}: no program", .{case.said});
            const fresh = (try ask(arena, io, tool, work, options, argv, try std.fmt.allocPrint(arena, "ends-fresh-{d}", .{number}), .{})).?;
            for (stayed.sums, fresh.sums, 0..) |a, b, part| if (!std.mem.eql(u8, a, b)) return try std.fmt.allocPrint(arena, "{s}: part {d} is not that of a compiler from nothing", .{ case.said, part });
        }
        const noted = Io.Dir.cwd().readFileAlloc(io, try std.fs.path.join(arena, &.{ stay_in, "ended" }), arena, .limited(1 << 16)) catch |err| if (err == error.FileNotFound) "" else return err;
        const ended = case.ended[@intFromBool(patches)];
        if (std.mem.count(u8, noted, "\n") != ended) return try std.fmt.allocPrint(arena, "{s}: {d} ends are noted, and there were {d}: {s}", .{ case.said, std.mem.count(u8, noted, "\n"), ended, noted });
        try said.print(arena, "llvm_parts: {s}: the program is there, and right\n", .{case.said});
    }
    return null;
}

fn beganOrNot(arena: Allocator, edit: Edit, why: ?[]const u8) ![]const u8 {
    return if (why) |line| std.fmt.allocPrint(arena, "after \"{s}\" the compiler that stays began from nothing, and no type has another layout: {s}", .{ edit.said, line }) else std.fmt.allocPrint(arena, "after \"{s}\" the compiler that stays went on, with the constants of a type that has another layout now", .{edit.said});
}

/// A command of the build is given again when it is told something else, and then the compiler has
/// the program in its cache and writes no file for LLVM. The parts have to be the same all the
/// same: two builds of one source are one program.
fn twice(arena: Allocator, io: Io, tool: []const u8, work: []const u8, argv: []const []const u8, said: *std.ArrayList(u8)) !?[]const u8 {
    const cache = try std.fs.path.join(arena, &.{ work, "again" });
    // In the compiler's cache, as every file is that the build makes: its path there is in the
    // debug information.
    const options = try makeOptions(arena, io, cache, "one place");
    const names = [_][]const u8{ "again-0", "again-1" };
    for (names) |name| if (try ask(arena, io, tool, work, options, argv, name, .{ .cache = cache, .debug_info = true }) == null)
        return "a program with debug information does not compile";
    for (0..parts) |part| {
        var texts: [names.len][]u8 = undefined;
        for (&texts, names) |*text, name| {
            text.* = try Io.Dir.cwd().readFileAlloc(io, try std.fmt.allocPrint(arena, "{s}/{s}/part{d}.bc", .{ work, name, part }), arena, .unlimited);
            forgetBuiltin(text.*);
        }
        if (!std.mem.eql(u8, texts[0], texts[1])) return try std.fmt.allocPrint(arena, "part {d} of a program that the compiler has in its cache is another than it was: {s}/again-{{0,1}}/part{d}.bc", .{ part, work, part });
    }
    for ([_][]const u8{ "again", "again-0", "again-1" }) |name| try Io.Dir.cwd().deleteTree(io, try std.fs.path.join(arena, &.{ work, name }));
    try said.print(arena, "llvm_parts: a program that the compiler has in its cache: 0 of {d} parts are others\n", .{parts});
    return null;
}

/// The directory of `builtin.zig` has a name that the compiler makes of the module's options, and of
/// the address at which it knows the processor (Builtin.zig `hash`). On macOS that is another address
/// each time that the compiler runs.
fn forgetBuiltin(text: []u8) void {
    var rest = text;
    while (std.mem.indexOf(u8, rest, "/builtin.zig")) |at| : (rest = rest[at + 1 ..]) {
        const digits = 2 * std.Build.Cache.bin_digest_len;
        if (at >= digits and std.mem.indexOfNone(u8, rest[at - digits .. at], "0123456789abcdef") == null) @memset(rest[at - digits .. at], '0');
    }
}

/// What the two made of one edit stays only when it is not right.
fn forget(arena: Allocator, io: Io, work: []const u8, number: usize) !void {
    for ([_][]const u8{ "stayed", "fresh" }) |who| try Io.Dir.cwd().deleteTree(io, try std.fmt.allocPrint(arena, "{s}/{s}-{d}", .{ work, who, number }));
}

fn write(arena: Allocator, io: Io, work: []const u8, name: []const u8, text: []const u8) !void {
    // As an editor saves: the compiler looks at a file's time and size before its content.
    const path = try std.fs.path.join(arena, &.{ work, name });
    const beside = try std.mem.concat(arena, u8, &.{ path, ".new" });
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = beside, .data = text });
    try Io.Dir.rename(.cwd(), beside, .cwd(), path, io);
}

/// Waits until a file that is saved now has a later time than those that were saved before. A new file
/// with the time of the question may have been saved before it or after it, so it counts as saved in the
/// middle of the build, and the next question begins from nothing (layouts.zig `learn`).
fn nextTick(arena: Allocator, io: Io, work: []const u8) !void {
    const saved = try clock(arena, io, work);
    while (try clock(arena, io, work) <= saved) try io.sleep(.fromMilliseconds(1), .awake);
}

/// A module as the build makes one: its path says what is in it. It has a function, because the parts
/// name no file of which they have nothing.
fn makeOptions(arena: Allocator, io: Io, work: []const u8, path: []const u8) ![]const u8 {
    const text = try std.fmt.allocPrint(arena, "pub noinline fn path() []const u8 {{\n    return \"{s}\";\n}}\n", .{path});
    var sum: [std.Build.Cache.bin_digest_len]u8 = undefined;
    std.crypto.hash.Blake3.hash(text, &sum, .{});
    const directory = try std.fs.path.join(arena, &.{ work, "o", &std.Build.Cache.binToHex(sum) });
    try Io.Dir.cwd().createDirPath(io, directory);
    const file = try std.fs.path.join(arena, &.{ directory, "options.zig" });
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = file, .data = text });
    return std.mem.concat(arena, u8, &.{ "-Moptions=", file });
}

/// How many compilers have been begun there that were to stay.
fn compilersIn(io: Io, stay_in: []const u8) !usize {
    var directory = try Io.Dir.cwd().openDir(io, stay_in, .{ .iterate = true });
    defer directory.close(io);
    var n: usize = 0;
    var it = directory.iterate();
    while (try it.next(io)) |entry| n += @intFromBool(std.mem.endsWith(u8, entry.name, ".arguments"));
    return n;
}

fn makeUnused(arena: Allocator, io: Io, work: []const u8, argv: []const []const u8) !void {
    try write(arena, io, work, "unused.zig", unused_text);
    for (unused) |name| {
        const made = try std.process.run(arena, io, .{ .argv = &.{ argv[0], "build-lib", "-fstrip", "-Osmall", "-mcpu", cpu, try std.fmt.allocPrint(arena, "-femit-bin={s}/{s}", .{ work, name }), try std.fmt.allocPrint(arena, "{s}/unused.zig", .{work}), "--cache-dir", try std.fs.path.join(arena, &.{ work, "cache" }), "--global-cache-dir", argv[2], "--zig-lib-dir", argv[1] } });
        if (made.term == .exited and made.term.exited == 0) continue;
        std.debug.print("{s}", .{made.stderr});
        return error.NoLibrary;
    }
}

/// The parts' sums, how many of them were written now, and why the compiler that stays began from
/// nothing, when it did.
const Made = struct { sums: [parts][]const u8, made: usize, anew: ?[]const u8 };

/// Words of the two reasons that the tool gives (stay.zig `tell`).
const reasons = [_][]const u8{ "this may have given a type another layout", "nobody knows which text the compiler has" };

/// The line of `text` that has one of the reasons, or null.
fn reasonIn(text: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| for (reasons) |words| if (std.mem.indexOf(u8, line, words) != null) return line;
    return null;
}

const Asked = struct {
    /// Where the compiler that stays is; without, one begins from nothing.
    stay_in: ?[]const u8 = null,
    /// The program does not compile.
    wrong: bool = false,
    /// The compiler's own one, beside the parts, when nothing is said.
    cache: ?[]const u8 = null,
    debug_info: bool = false,
};

/// Null when the program did not compile. Says why, unless it is `wrong`. The parts are in the
/// directory `name`.
fn ask(arena: Allocator, io: Io, tool: []const u8, work: []const u8, options: []const u8, argv: []const []const u8, name: []const u8, asked: Asked) !?Made {
    const out = try std.fs.path.join(arena, &.{ work, name });
    try Io.Dir.cwd().createDirPath(io, out);
    var command: std.ArrayList([]const u8) = .empty;
    try command.appendSlice(arena, &.{ tool, "--least=1" });
    if (asked.stay_in) |where| try command.append(arena, try std.mem.concat(arena, u8, &.{ "--stay=", where }));
    try command.append(arena, try std.fmt.allocPrint(arena, "--inputs={s}/inputs", .{out}));
    for (0..parts) |i| try command.appendSlice(arena, &.{
        try std.fmt.allocPrint(arena, "--part={s}/part{d}.bc", .{ out, i }),
        try std.fmt.allocPrint(arena, "--sum={s}/part{d}.sum", .{ out, i }),
    });
    // The one that stays is known by its arguments, so they are the same each time.
    const cache = asked.cache orelse try std.fs.path.join(arena, &.{ if (asked.stay_in != null) work else out, "cache" });
    try command.appendSlice(arena, &.{ "--", argv[0], "build-exe", if (asked.debug_info) "-fno-strip" else "-fstrip", "-Odebug", "-mcpu", cpu, "--dep", "options", try std.fmt.allocPrint(arena, "-Mroot={s}/main.zig", .{work}), options, "--name", "stays", "--cache-dir", cache, "--global-cache-dir", argv[2], "--build-root", work, "--zig-lib-dir", argv[1] });
    // A file of now, by the clock of the file system.
    const now = try std.fs.path.join(arena, &.{ out, "now" });
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = now, .data = "" });
    const before = (try Io.Dir.cwd().statFile(io, now, .{})).mtime.nanoseconds;
    const ran = try std.process.run(arena, io, .{ .argv = command.items });
    if (ran.term != .exited) return error.ToolEnded;
    if (ran.term.exited != 0) {
        if (!asked.wrong) std.debug.print("{s}", .{ran.stderr});
        return null;
    }
    var made: Made = .{ .sums = undefined, .made = 0, .anew = reasonIn(ran.stderr) };
    for (&made.sums, 0..) |*sum, i| {
        sum.* = try Io.Dir.cwd().readFileAlloc(io, try std.fmt.allocPrint(arena, "{s}/part{d}.sum", .{ out, i }), arena, .limited(1024));
        made.made += @intFromBool((try Io.Dir.cwd().statFile(io, try std.fmt.allocPrint(arena, "{s}/part{d}.bc", .{ out, i }), .{})).mtime.nanoseconds >= before);
    }
    return made;
}

/// What the program says when it runs: with `stay_in` the one that is patched, else one that the
/// compiler makes from nothing. Null when it did not compile.
fn says(arena: Allocator, io: Io, tool: []const u8, work: []const u8, options: []const u8, argv: []const []const u8, name: []const u8, stay_in: ?[]const u8) !?struct { text: []const u8, anew: ?[]const u8, words: []const u8 } {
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
    try command.appendSlice(arena, &.{ argv[0], "build-exe", "-Odebug", "-mcpu", cpu, try std.fs.path.join(arena, &.{ work, unused[0] }), try std.fs.path.join(arena, &.{ work, unused[1] }), "--dep", "options", try std.fmt.allocPrint(arena, "-Mroot={s}/main.zig", .{work}), options, "--name", "patched", "--cache-dir", cache, "--global-cache-dir", argv[2], "--build-root", work, "--zig-lib-dir", argv[1] });
    if (stay_in == null) try command.append(arena, try std.mem.concat(arena, u8, &.{ "-femit-bin=", program }));
    const made = try std.process.run(arena, io, .{ .argv = command.items });
    if (made.term != .exited) return error.ToolEnded;
    if (made.term.exited != 0) return null;
    const ran = try std.process.run(arena, io, .{ .argv = &.{program} });
    return .{ .text = try std.fmt.allocPrint(arena, "{s}{s}{f}", .{ ran.stdout, ran.stderr, ran.term }), .anew = reasonIn(made.stderr), .words = made.stderr };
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
