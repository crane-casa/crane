//! Whether two builds of races.zig have the same reports of the thread checker: the
//! program made whole and the one made in parts (GitHub #1818).
//!
//! A part could lose what the checker needs - a function without its calls into the
//! runtime, a stack without its frames, a name that a suppression goes by - and every
//! test would pass all the same. So the reports are compared as they are written, but for
//! what is another in each run - the process's and the threads' numbers, and addresses -
//! and for the compiler's numbers in the functions' names, which a program in parts has
//! others of (split.zig).

const std = @import("std");
const linked = @import("linked.zig");
const Allocator = std.mem.Allocator;

/// The two sides of each fault in races.zig, and what its report begins with.
const faults = [_]struct { report: []const u8, sides: [2][]const u8 }{
    .{ .report = "WARNING: ThreadSanitizer: data race", .sides = .{ "races.writes", "races_other.reads" } },
    .{ .report = "WARNING: ThreadSanitizer: lock-order-inversion", .sides = .{ "races.takesFirst", "races_other.takesSecond" } },
};

/// Why the reports `whole` and `parts` do not show that the program in parts, linked of
/// `objects`, is checked as the whole one is; null when they do.
pub fn check(arena: Allocator, whole: []const u8, parts: []const u8, objects: []const []const u8) !?[]const u8 {
    const a = try withoutNumbers(arena, whole);
    const b = try withoutNumbers(arena, parts);
    for (faults) |fault| {
        if (std.mem.indexOf(u8, a, fault.report) == null) return try std.fmt.allocPrint(arena, "the whole program has no report \"{s}\"", .{fault.report});
        for (fault.sides) |side| if (std.mem.indexOf(u8, a, side) == null) return try std.fmt.allocPrint(arena, "the reports have no function {s}: the checker finds the names with llvm-symbolizer or addr2line, one of which must be on PATH", .{side});
        if (try partOf(arena, objects, fault.sides[0]) == try partOf(arena, objects, fault.sides[1])) return try std.fmt.allocPrint(arena, "{s} and {s} are in one part, so nothing is shown: give the program more parts", .{ fault.sides[0], fault.sides[1] });
    }
    if (std.mem.eql(u8, a, b)) return null;
    var x = std.mem.splitScalar(u8, a, '\n');
    var y = std.mem.splitScalar(u8, b, '\n');
    while (true) {
        const p = x.next() orelse "";
        const q = y.next() orelse "";
        if (!std.mem.eql(u8, p, q)) return try std.fmt.allocPrint(arena, "the reports differ: whole \"{s}\", in parts \"{s}\"", .{ p, q });
    }
}

/// Which of `objects` defines the function called `name`.
fn partOf(arena: Allocator, objects: []const []const u8, name: []const u8) !usize {
    for (objects, 0..) |object, i| for (linked.functionsOf(arena, object) catch |err| if (err == error.NoSymbols) continue else return err) |f| {
        if (std.mem.eql(u8, f.name, name)) return i;
    };
    return error.NoSuchFunction;
}

/// `text` without its addresses, without what stands in brackets with a number of the run
/// or of the build in it, and without the compiler's numbers in a name.
fn withoutNumbers(arena: Allocator, text: []const u8) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    outer: while (i < text.len) {
        if (text[i] == '(') if (std.mem.indexOfScalarPos(u8, text, i, ')')) |end| {
            for ([_][]const u8{ "pid=", "tid=", "BuildId: ", "+0x", "0x" }) |number| if (std.mem.indexOf(u8, text[i..end], number) != null) {
                i = end + 1;
                continue :outer;
            };
        };
        if (std.mem.startsWith(u8, text[i..], "0x")) {
            i += 2;
            while (i < text.len and std.ascii.isHex(text[i])) i += 1;
            continue;
        }
        try out.append(arena, text[i]);
        i += 1;
        // `Thread.callFn__func_785`
        if (text[i - 1] != '_' or i == text.len or !std.ascii.isDigit(text[i])) continue;
        const word = std.mem.trimEnd(u8, text[0 .. i - 1], "abcdefghijklmnopqrstuvwxyz");
        if (word.len == i - 1 or !std.mem.endsWith(u8, word, "__")) continue;
        while (i < text.len and std.ascii.isDigit(text[i])) i += 1;
    }
    return out.items;
}

const testing = std.testing;

test "withoutNumbers: two runs of one program say the same" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const one = "WARNING: ThreadSanitizer: data race (pid=17)\n  Read of size 8 at 0xaaaaaad9ed40 by main thread:\n    #0 races_other.reads /src/races_other.zig:11 (races+0x1f20d8)\n  Thread T1 (tid=18, finished) created by main thread at:\n    #1 f(u8) (libc.so.6+0x284c0) (BuildId: bdc1)\n";
    const two = "WARNING: ThreadSanitizer: data race (pid=9)\n  Read of size 8 at 0x55d0 by main thread:\n    #0 races_other.reads /src/races_other.zig:11 (races+0x77)\n  Thread T1 (tid=10, running) created by main thread at:\n    #1 f(u8) (libc.so.6+0x284c0) (BuildId: bdc1)\n";
    try testing.expectEqualStrings(try withoutNumbers(arena, one), try withoutNumbers(arena, two));
    try testing.expect(std.mem.indexOf(u8, try withoutNumbers(arena, one), "races_other.zig:11") != null);
    try testing.expect(std.mem.indexOf(u8, try withoutNumbers(arena, one), "f(u8)") != null);
    try testing.expectEqualStrings("    #2 Thread.callFn__func_ /lib/Thread.zig:481 a_1 __b", try withoutNumbers(arena, "    #2 Thread.callFn__func_785 /lib/Thread.zig:481 a_1 __b"));
}
