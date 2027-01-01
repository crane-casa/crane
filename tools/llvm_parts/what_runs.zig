//! Which functions of a release run, by the names that the compiler gives them: the splitter puts
//! them into one part (split.zig, `Choice.runs`; GitHub #2039).
//!
//! A counted profile is recorded in a program that LLVM has optimized once. Many of the
//! compiler's functions are no functions any more then: they were copied into others. So the
//! recording has two sources. The counters say which functions ran, and an index of the program
//! says what each of those is made of (made_of.zig). What comes of both stands at the end of the
//! profile, one name a line, and the next release is divided by it.
//!
//! Behind it stands a sum of the name of every function that the program had. One that was not
//! there is new or has changed since then, and nobody has seen whether it runs: it counts as one
//! that does. Else what was written today would lie apart from what calls it, and LLVM copies no
//! function from one part into another.
//!
//! Both texts are written and read here. The tool that divides a program and the one that
//! records a profile (tools/release/counted_profile.zig) are two programs.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

pub const Error = error{BadList} || Allocator.Error;

/// What the name of an entrance has after that of its function: a cold part calls a function of the
/// first one by it (split.zig, `Splitter.entered`), and it stands where its function does
/// (tools/release/by_use.zig).
pub const of_entrance = ".entrance";

/// What the functions of a program are made of.
pub const Index = struct {
    names: []const []const u8,
    /// For each function the number of its name, and of the name of each that was copied into it.
    functions: []const []const u32,

    const names_line = "names: ";
    const functions_line = "functions: ";

    pub fn write(self: Index, w: *Io.Writer) Io.Writer.Error!void {
        try w.print("{s}{d}\n", .{ names_line, self.names.len });
        for (self.names) |name| try w.print("{s}\n", .{name});
        try w.print("{s}{d}\n", .{ functions_line, self.functions.len });
        for (self.functions) |numbers| {
            for (numbers, 0..) |number, i| try w.print("{s}{d}", .{ if (i == 0) "" else " ", number });
            try w.writeByte('\n');
        }
    }

    /// `text` as `write` has it, or several such texts, one after the other: those of the parts of
    /// a program. The names point into it.
    pub fn read(arena: Allocator, text: []const u8) Error!Index {
        var lines = std.mem.splitScalar(u8, text, '\n');
        var names: std.ArrayList([]const u8) = .empty;
        var functions: std.ArrayList([]const u32) = .empty;
        while (lines.next()) |line| {
            if (line.len == 0 and lines.peek() == null) break;
            const first: u32 = @intCast(names.items.len);
            const names_here = try countIn(line, names_line);
            for (0..names_here) |_| try names.append(arena, lines.next() orelse return error.BadList);
            for (0..try countIn(lines.next() orelse return error.BadList, functions_line)) |_| {
                var said = std.mem.splitScalar(u8, lines.next() orelse return error.BadList, ' ');
                var numbers: std.ArrayList(u32) = .empty;
                while (said.next()) |number| {
                    const n = std.fmt.parseInt(u32, number, 10) catch return error.BadList;
                    if (n >= names_here) return error.BadList;
                    try numbers.append(arena, first + n);
                }
                try functions.append(arena, numbers.items);
            }
        }
        return .{ .names = names.items, .functions = functions.items };
    }

    /// Those of `ran` that the program has, and the names of what they are made of; each once. The
    /// others are the engine's adapter's: no function of the compiler's.
    pub fn madeOf(self: Index, arena: Allocator, ran: []const []const u8) Error![]const []const u8 {
        var at: std.StringHashMapUnmanaged(u32) = .empty;
        try at.ensureTotalCapacity(arena, @intCast(self.functions.len));
        for (self.functions, 0..) |numbers, i| at.putAssumeCapacity(self.names[numbers[0]], @intCast(i));
        var out: std.StringArrayHashMapUnmanaged(void) = .empty;
        for (ran) |name| {
            const function = at.get(name) orelse continue;
            for (self.functions[function]) |number| try out.put(arena, self.names[number], {});
        }
        return out.keys();
    }
};

fn countIn(line: []const u8, before: []const u8) Error!usize {
    return std.fmt.parseInt(u32, std.mem.cutPrefix(u8, line, before) orelse return error.BadList, 10) catch error.BadList;
}

// ----------------------------------------------------------------------------
// The list in a profile.

/// What a profile says of the compiler's functions.
pub const Seen = struct {
    /// The names of those that run.
    runs: []const []const u8 = &.{},
    /// `sumOf` each name that the program had, and each of them without the compiler's numbers; in
    /// order, each once. Empty: nobody said it, and only what is among `runs` runs.
    known: []const u32 = &.{},
};

/// Of a name. One of 28,000 new functions has the sum of one of 150,000 others, and is where it
/// would be without this.
pub fn sumOf(name: []const u8) u32 {
    return @truncate(std.hash.Wyhash.hash(0, name));
}

/// The words with which the compiler ends the name of a kind of thing before its number.
const numbered = [_][]const u8{ "__anon_", "__struct_", "__func_", "__enum_", "__union_", "__opaque_" };

/// `name` without the numbers that the compiler ends the names of its kinds with, and without the one
/// that it ends the second function of a name with (`Rect.clear.2`), which the debug information does
/// not have.
pub fn withoutNumbers(arena: Allocator, whole: []const u8) Allocator.Error![]const u8 {
    const digits = std.mem.trimEnd(u8, whole, "0123456789");
    const name = if (digits.len < whole.len and digits.len > 1 and digits[digits.len - 1] == '.') digits[0 .. digits.len - 1] else whole;
    if (std.mem.indexOf(u8, name, "__") == null) return name;
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < name.len) {
        try out.append(arena, name[i]);
        i += 1;
        if (name[i - 1] == '_') for (numbered) |kind| if (std.mem.endsWith(u8, out.items, kind)) {
            while (i < name.len and std.ascii.isDigit(name[i])) i += 1;
            break;
        };
    }
    return if (out.items.len == name.len) name else out.items;
}

/// `Seen`, to be asked of a hundred thousand functions.
pub const Runs = struct {
    names: std.StringHashMapUnmanaged(void) = .empty,
    /// The same names without the compiler's numbers.
    kinds: std.StringHashMapUnmanaged(void) = .empty,
    known: []const u32 = &.{},

    pub fn init(arena: Allocator, seen: Seen) Allocator.Error!Runs {
        var self: Runs = .{ .known = seen.known };
        for (seen.runs) |name| {
            try self.names.put(arena, name, {});
            try self.kinds.put(arena, try withoutNumbers(arena, name), {});
        }
        return self;
    }

    fn knows(self: *const Runs, name: []const u8) bool {
        return std.sort.binarySearch(u32, self.known, sumOf(name), struct {
            fn order(sum: u32, other: u32) std.math.Order {
                return std.math.order(sum, other);
            }
        }.order) != null;
    }

    /// Whether the function `name` runs, as far as anybody knows.
    pub fn has(self: *const Runs, arena: Allocator, name: []const u8) Allocator.Error!bool {
        if (self.names.contains(name)) return true;
        const kind = try withoutNumbers(arena, name);
        // A list may name all of a kind.
        if (self.names.contains(kind)) return true;
        if (self.known.len == 0 or self.knows(name)) return false;
        // Its number is made of what it does. Changed, it is one of its kind.
        if (kind.len != name.len and self.knows(kind)) return self.kinds.contains(kind);
        return true;
    }
};

/// The sums of `names` and of them without their numbers, as `Seen.known` has them.
pub fn sumsOf(arena: Allocator, names: []const []const u8) Allocator.Error![]const u32 {
    var sums: std.ArrayList(u32) = .empty;
    for (names) |name| try sums.appendSlice(arena, &.{ sumOf(name), sumOf(try withoutNumbers(arena, name)) });
    std.mem.sortUnstable(u32, sums.items, {}, std.sort.asc(u32));
    var kept: usize = 0;
    for (sums.items) |sum| if (kept == 0 or sums.items[kept - 1] != sum) {
        sums.items[kept] = sum;
        kept += 1;
    };
    return sums.items[0..kept];
}

/// The sums as text, eight digits each.
pub fn writeSums(w: *Io.Writer, sums: []const u32) Io.Writer.Error!void {
    for (sums) |sum| try w.print("{x:0>8}", .{sum});
    try w.writeByte('\n');
}

pub fn readSums(arena: Allocator, line: []const u8) Error![]const u32 {
    const text = std.mem.cutSuffix(u8, line, "\n") orelse line;
    if (text.len % 8 != 0) return error.BadList;
    const sums = try arena.alloc(u32, text.len / 8);
    for (sums, 0..) |*sum, i| {
        sum.* = std.fmt.parseInt(u32, text[i * 8 ..][0..8], 16) catch return error.BadList;
        if (i > 0 and sum.* <= sums[i - 1]) return error.BadList;
    }
    return sums;
}

const list_line = "what runs: ";
const known_line = "of functions: ";

/// The end of a profile's text.
pub fn writeSeen(w: *Io.Writer, seen: Seen) Io.Writer.Error!void {
    if (seen.runs.len == 0) return;
    try w.print("{s}{d}\n", .{ list_line, seen.runs.len });
    for (seen.runs) |name| try w.print("{s}\n", .{name});
    if (seen.known.len == 0) return;
    try w.writeAll(known_line);
    try writeSums(w, seen.known);
}

/// A profile's text up to that, and what it says: nothing in a profile that was recorded before
/// there was such a list. The names point into it.
pub fn cutSeen(arena: Allocator, profile: []const u8) Error!struct { []const u8, Seen } {
    const at = std.mem.lastIndexOf(u8, profile, "\n" ++ list_line) orelse return .{ profile, .{} };
    var lines = std.mem.splitScalar(u8, profile[at + 1 ..], '\n');
    const names = try arena.alloc([]const u8, try countIn(lines.first(), list_line));
    for (names) |*name| {
        name.* = lines.next() orelse return error.BadList;
        if (name.len == 0) return error.BadList;
    }
    var seen: Seen = .{ .runs = names };
    if (lines.peek()) |line| if (std.mem.cutPrefix(u8, line, known_line)) |sums| {
        seen.known = try readSums(arena, sums);
        _ = lines.next();
    };
    if (lines.next()) |last| if (last.len != 0 or lines.next() != null) return error.BadList;
    return .{ profile[0 .. at + 1], seen };
}

// ----------------------------------------------------------------------------

const testing = std.testing;

test "an index is read as it was written, the indexes of several parts as one" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const parts = [_]Index{
        .{ .names = &.{ "a.run", "b.small", "c.f__func_812" }, .functions = &.{ &.{ 0, 1, 2 }, &.{2} } },
        .{ .names = &.{ "d.run(.{ .x = 1 })", "b.small" }, .functions = &.{&.{ 0, 1 }} },
        .{ .names = &.{}, .functions = &.{} },
    };
    var text: Io.Writer.Allocating = .init(arena);
    for (parts) |part| try part.write(&text.writer);
    const all: Index = try .read(arena, text.written());
    try testing.expectEqual(@as(usize, 5), all.names.len);
    try testing.expectEqualDeep(@as([]const []const u32, &.{ &.{ 0, 1, 2 }, &.{2}, &.{ 3, 4 } }), all.functions);
    // One that ran, one that ran of the second part, one of the adapter's.
    const made = try all.madeOf(arena, &.{ "a.run", "d.run(.{ .x = 1 })", "v8_Value_New" });
    try testing.expectEqualDeep(@as([]const []const u8, &.{ "a.run", "b.small", "c.f__func_812", "d.run(.{ .x = 1 })" }), made);
    try testing.expectEqual(@as(usize, 0), (try all.madeOf(arena, &.{})).len);
    // A name that no part of it has, a number that is none, and an end too early.
    for ([_][]const u8{ "names: 1\na\nfunctions: 1\n1\n", "names: 1\na\nfunctions: 1\nx\n", "names: 2\na\n", "names: 1\na\n", "a\n", "\n\n" }) |bad| try testing.expectError(error.BadList, Index.read(arena, bad));
}

test "what a profile has seen is cut from its end, and one that says nothing is itself" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const before = "crane counted profile 1\ntarget: x\nfunctions: 1\nwhat.runs\t1/1\tff\t1 2\n";
    const names = [_][]const u8{ "what.runs", "mem.eql(u8)", "a \"b\", c" };
    for ([_][]const u32{ &.{}, &.{ 0, 0xab, 0xffffffff } }) |known| {
        var text: Io.Writer.Allocating = .init(arena);
        try text.writer.writeAll(before);
        try writeSeen(&text.writer, .{ .runs = &names, .known = known });
        const rest, const seen = try cutSeen(arena, text.written());
        try testing.expectEqualStrings(before, rest);
        try testing.expectEqualDeep(Seen{ .runs = &names, .known = known }, seen);
    }
    const same, const none = try cutSeen(arena, before);
    try testing.expectEqualStrings(before, same);
    try testing.expectEqualDeep(Seen{}, none);
    for ([_][]const u8{
        "x\nwhat runs: 2\na\n",
        "x\nwhat runs: 1\na\nb\n",
        "x\nwhat runs: 1\n\n",
        "x\nwhat runs: many\n",
        // A sum that is cut off, one that is no number, two in another order, and a line too many.
        "x\nwhat runs: 1\na\nof functions: 0000001\n",
        "x\nwhat runs: 1\na\nof functions: 0000000g\n",
        "x\nwhat runs: 1\na\nof functions: 0000000200000001\n",
        "x\nwhat runs: 1\na\nof functions: 00000001\nb\n",
    }) |bad| try testing.expectError(error.BadList, cutSeen(arena, bad));
}

test "a function that nobody has seen counts as one that runs, and one that was seen not to does not" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const all = [_][]const u8{ "dom.append", "dom.append.2", "dom.seldom", "mem.eql__anon_12", "mem.eql__anon_77", "print.all__func_5", "a.S__struct_3.f" };
    const seen: Seen = .{ .runs = &.{ "dom.append", "mem.eql__anon_12" }, .known = try sumsOf(arena, &all) };
    try testing.expectEqual(@as(usize, 10), seen.known.len);
    const runs: Runs = try .init(arena, seen);
    const cases = [_]struct { []const u8, bool }{
        .{ "dom.append", true },
        // The list has the name that the source gives it, and that is one for both.
        .{ "dom.append.2", true },
        .{ "dom.seldom", false },
        .{ "mem.eql__anon_12", true },
        .{ "mem.eql__anon_77", false },
        // Written since then.
        .{ "dom.prepend", true },
        .{ "mem.last__anon_4", true },
        // Changed since then: some of the first kind run, and none of the others.
        .{ "mem.eql__anon_13", true },
        .{ "print.all__func_6", false },
        .{ "a.S__struct_4.f", false },
        .{ "a.S__struct_3.g", true },
    };
    for (cases) |case| testing.expectEqual(case[1], try runs.has(arena, case[0])) catch |err| {
        std.debug.print("{s}\n", .{case[0]});
        return err;
    };
    // A profile that does not say what was there: only what it names runs, or is of a kind that it names.
    const old: Runs = try .init(arena, .{ .runs = &.{ "dom.append", "mem.eql__anon_" } });
    for ([_][]const u8{ "dom.append", "dom.prepend", "mem.eql__anon_13", "mem.last__anon_4" }, [_]bool{ true, false, true, false }) |name, is| try testing.expectEqual(is, try old.has(arena, name));
}

test "a name without the compiler's numbers" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    for ([_][2][]const u8{
        .{ "dom.node.append", "dom.node.append" },
        .{ "walk__func_123.step__anon_45", "walk__func_.step__anon_" },
        .{ "Map(u8,__struct_9065).get", "Map(u8,__struct_).get" },
        .{ "__jmptab_12", "__jmptab_12" },
        .{ "a__anon_x", "a__anon_x" },
        // The second and the twelfth function of one name.
        .{ "Rect.clear.2", "Rect.clear" },
        .{ "walk__func_123.step.12", "walk__func_.step" },
        .{ "Rect.clear.2x", "Rect.clear.2x" },
        .{ ".2", ".2" },
        .{ "", "" },
    }) |case| try testing.expectEqualStrings(case[1], try withoutNumbers(state.allocator(), case[0]));
}
