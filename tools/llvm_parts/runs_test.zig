//! split.zig's division of a release: what runs is together in the first part, with what only it
//! uses, and what one part alone uses is private to it.

const std = @import("std");
const bitstream = @import("bitstream.zig");
const split = @import("split.zig");
const check = @import("check.zig");
const samples = @import("parts_test.zig");
const Declared = @import("copied.zig").Declared;
const what_runs = @import("what_runs.zig");
const Runs = what_runs.Runs;
const testing = std.testing;
const Allocator = std.mem.Allocator;
const module_code = split.module_code;

const count = 4;

const Divided = struct {
    /// The sample's eight functions: the name that the parts have for each, and which part has it.
    names: [8][]const u8 = undefined,
    of: [8]u32 = undefined,
    /// What each part says of the functions and variables that it defines, in the order in which they stand there:
    /// only it knows them.
    private: [count]std.array_hash_map.String(bool) = @splat(.empty),

    fn init(arena: Allocator, text: []const u8, choice: split.Choice) !Divided {
        const padded = try bitstream.padded(arena, text);
        var splitter: split.Splitter = try .init(arena, padded, count, choice);
        const names = try splitter.namesOfAll();
        var checker: check.Checker = .init(testing.allocator, padded, names, splitter.alike);
        defer checker.deinit();
        checker.to_copy = splitter.lent;
        checker.visible = splitter.visible;
        checker.entered = splitter.entered;
        checker.copies = splitter.copies;
        var self: Divided = .{};
        var functions: usize = 0;
        for (splitter.named.items, 0..) |n, value| if (n.kind == .function and functions < self.of.len) {
            self.names[functions] = names[value];
            self.of[functions] = n.part;
            functions += 1;
        };
        for (&self.private, 0..) |*private, number| {
            const part = try splitter.part(@intCast(number));
            try testing.expectEqual(@as(?check.Fault, null), try checker.next(part));
            try readPrivate(arena, part.text, private);
        }
        try testing.expectEqual(@as(?check.Fault, null), checker.end());
        return self;
    }

    fn readPrivate(arena: Allocator, text: []const u8, private: *std.array_hash_map.String(bool)) !void {
        var stream: std.Io.Reader = .fixed(try arena.dupe(u8, text));
        var reader: std.zig.llvm.BitcodeReader = .init(arena, .{ .reader = &stream });
        try reader.checkMagic(split.magic);
        var records: std.ArrayList(struct { u32, []const u64 }) = .empty;
        var names: []const u8 = "";
        while (try reader.next()) |item| switch (item) {
            .start_block => |b| if (b.id != split.block.module and b.id != split.block.names) try reader.skipBlock(b),
            .end_block => {},
            .record => |r| if (r.blob.len > 0) {
                names = try arena.dupe(u8, r.blob);
            } else try records.append(arena, .{ r.id, try arena.dupe(u64, r.operands) }),
        };
        for (records.items) |r| {
            const linkage, const defined = switch (r[0]) {
                module_code.function => .{ r[1][split.function_field.linkage], r[1][split.function_field.is_declaration] == 0 },
                module_code.variable => .{ r[1][split.variable_field.linkage], r[1][split.variable_field.value] != 0 },
                else => continue,
            };
            if (defined) try private.put(arena, names[@intCast(r[1][0])..][0..@intCast(r[1][1])], linkage == split.linkage.internal or linkage == split.linkage.private);
        }
    }
};

/// The functions that are in the first part, by their places in the sample.
fn expectFirst(places: []const usize, divided: *const Divided) !void {
    for (divided.of, 0..) |part, i| if ((std.mem.indexOfScalar(usize, places, i) != null) != (part == 0)) {
        for (divided.names, divided.of) |name, has| std.debug.print("{s} in part {d}\n", .{ name, has });
        return error.AnotherDivision;
    };
}

fn setOf(arena: Allocator, names: []const []const u8) !Runs {
    return .init(arena, .{ .runs = names });
}

test "what runs is in the first part, and nothing else is" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const text = try (samples.Sample{}).text(arena);
    const names = (try Divided.init(arena, text, .{})).names;
    // By their names, one of them with a number of the compiler's.
    const runs = try setOf(arena, &.{ names[5], names[7], names[2], "nothing.of__func_1" });
    const divided: Divided = try .init(arena, text, .{ .runs = &runs, .keeps_private = true, .constants = 1 });
    try expectFirst(&.{ 2, 5, 7 }, &divided);
    // By a name without numbers all of its kind.
    const kind = try setOf(arena, &.{"sample__struct_.f__func_"});
    const both: Divided = try .init(arena, text, .{ .runs = &kind, .constants = 1 });
    try expectFirst(&.{ 6, 7 }, &both);
    // And with them what was not there when that was seen: here the fourth.
    const there = try what_runs.sumsOf(arena, &.{ names[0], names[1], names[2], names[4], names[5], names[6], names[7] });
    const one: Runs = try .init(arena, .{ .runs = &.{names[5]}, .known = there });
    const since: Divided = try .init(arena, text, .{ .runs = &one, .constants = 1 });
    try expectFirst(&.{ 3, 5 }, &since);
    // One part is one part.
    const alone: split.Splitter = try .init(arena, try bitstream.padded(arena, text), 1, .{ .runs = &runs, .follows = true, .keeps_private = true });
    for (alone.named.items) |n| if (n.kind == .function and n.private) try testing.expectEqual(@as(u32, 0), n.part);
}

test "what is private in a release is private in its only part too" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const padded = try bitstream.padded(arena, try (samples.Sample{}).text(arena));
    var splitter: split.Splitter = try .init(arena, padded, 1, .ofRelease(&.{}, null, null));
    var checker: check.Checker = .init(testing.allocator, padded, try splitter.namesOfAll(), splitter.alike);
    defer checker.deinit();
    checker.to_copy = splitter.lent;
    checker.visible = splitter.visible;
    const part = try splitter.part(0);
    try testing.expectEqual(@as(?check.Fault, null), try checker.next(part));
    try testing.expectEqual(@as(?check.Fault, null), checker.end());
    var of: std.array_hash_map.String(bool) = .empty;
    try Divided.readPrivate(arena, part.text, &of);
    var private: usize = 0;
    for (splitter.named.items, 0..) |n, value| if (n.part == 0 and n.private) {
        try testing.expectEqual(@as(?bool, true), of.get(splitter.nameOf(value)));
        private += 1;
    };
    try testing.expect(private > 1);
}

test "a function goes to its users where they are all in one part, and is private there" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    // Each calls the next one, up to the sixth. The last two call each other.
    const text = try (samples.Sample{ .calls = .{ 1, 2, 3, 4, 5, 0, 7, 6 } }).text(arena);
    const runs = try setOf(arena, &.{"sample0.f"});
    const divided: Divided = try .init(arena, text, .{ .runs = &runs, .follows = true, .keeps_private = true, .constants = 1 });
    try expectFirst(&.{ 0, 1, 2, 3, 4, 5 }, &divided);
    // What only the first part uses is private to it. The first of them is what others know.
    try testing.expectEqual(@as(?bool, true), divided.private[0].get(divided.names[1]));
    try testing.expectEqual(@as(?bool, false), divided.private[0].get(divided.names[0]));
    // Without that wish it is everybody's, and each function goes by what it is in.
    const all: Divided = try .init(arena, text, .{ .runs = &runs, .constants = 1 });
    try expectFirst(&.{0}, &all);
    for (&all.private) |*private| if (private.get(all.names[1])) |is| try testing.expect(!is);
    // A small one that what runs calls is there whoever else calls it: here the third does too.
    const shared = try (samples.Sample{ .calls = .{ 1, 3, 1, 4, 5, 3, 7, 6 } }).text(arena);
    const with_small: Divided = try .init(arena, shared, .{ .runs = &runs, .follows = true, .keeps_private = true, .constants = 1 });
    try expectFirst(&.{ 0, 1, 3, 4, 5 }, &with_small);
    // One of more instructions than was said is not.
    const small: Divided = try .init(arena, text, .{ .runs = &runs, .follows = true, .follows_what_runs = 1, .keeps_private = true, .constants = 1 });
    try expectFirst(&.{0}, &small);
    // What runs does not go after a user that does not, even where that is its only one.
    const inner = try setOf(arena, &.{divided.names[4]});
    const stays: Divided = try .init(arena, text, .{ .runs = &inner, .follows = true, .keeps_private = true, .constants = 1 });
    try expectFirst(&.{ 4, 5 }, &stays);
}

test "a release without debug information has the same functions in each part" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    var texts: [2][]const u8 = undefined;
    for (&texts, [_]bool{ false, true }) |*text, lines| text.* = try bitstream.padded(arena, try (samples.Sample{ .calls = .{ 1, 3, 1, 4, 5, 3, 7, 6 }, .lines = lines, .has_others = true }).text(arena));
    const runs = try setOf(arena, &.{"sample0.f"});
    var first: std.AutoHashMapUnmanaged(usize, void) = .empty;
    for (1..80) |most| {
        var splitters: [2]split.Splitter = undefined;
        for (&splitters, texts) |*splitter, text| splitter.* = try .init(arena, text, count, .{ .runs = &runs, .follows = true, .follows_what_runs = most, .keeps_private = true, .constants = 1, .copies = most });
        var in_first: usize = 0;
        for (splitters[0].bodies.items, splitters[1].bodies.items) |a, b| {
            try testing.expectEqualStrings(splitters[0].nameOf(a.of), splitters[1].nameOf(b.of));
            try testing.expectEqual(a.part, b.part);
            try testing.expectEqual(splitters[0].copies[a.of], splitters[1].copies[b.of]);
            in_first += @intFromBool(a.part == 0);
        }
        try first.put(arena, in_first, {});
    }
    // The bound did decide.
    try testing.expect(first.count() > 2);
}

test "a variable that changes is with everything that names it when what runs names it" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const variable = "sample.state";
    // The second function writes it, and those with an even place read it.
    const text = try (samples.Sample{ .writes = true }).text(arena);
    const names = (try Divided.init(arena, text, .{})).names;
    const reads = try setOf(arena, &.{names[4]});
    const divided: Divided = try .init(arena, text, .{ .runs = &reads, .keeps_private = true });
    try expectFirst(&.{ 0, 1, 2, 4, 6 }, &divided);
    try testing.expectEqual(@as(?bool, true), divided.private[0].get(variable));
    // What runs does not name it: it is where its name says, and the link sees it.
    const others = try setOf(arena, &.{ names[3], names[5] });
    const apart: Divided = try .init(arena, text, .{ .runs = &others, .keeps_private = true });
    try expectFirst(&.{ 3, 5 }, &apart);
    var seen: usize = 0;
    for (&apart.private) |*private| if (private.get(variable)) |is| {
        try testing.expect(!is);
        seen += 1;
    };
    try testing.expectEqual(@as(usize, 1), seen);
}

test "a variable of a function that is copied is one of whoever it is copied into" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    // The fourth, which runs, calls the fifth, and that one reads the variable.
    const text = try (samples.Sample{ .writes = true, .ends = .{ "fourth", "fifth" } }).text(arena);
    const runs = try setOf(arena, &.{"sample.fourth"});
    const alone: Divided = try .init(arena, text, .{ .runs = &runs, .keeps_private = true });
    try expectFirst(&.{3}, &alone);
    const functions = [_]Declared{.{ .file = &.{"sample"}, .inside = &.{}, .name = "fifth" }};
    const divided: Divided = try .init(arena, text, .{ .runs = &runs, .keeps_private = true, .functions = &functions });
    try expectFirst(&.{ 0, 1, 2, 3, 4, 6 }, &divided);
    try testing.expectEqual(@as(?bool, true), divided.private[0].get("sample.state"));
}

test "a variable that one function alone names is where that function is, and private to it" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const text = try (samples.Sample{ .writes = true, .alone = true }).text(arena);
    const names = (try Divided.init(arena, text, .{})).names;
    for ([_]usize{ 4, 5 }) |place| {
        const runs = try setOf(arena, &.{names[place]});
        const divided: Divided = try .init(arena, text, .{ .runs = &runs, .keeps_private = true });
        try expectFirst(&.{place}, &divided);
        for (&divided.private, 0..) |*private, part| try testing.expectEqual(@as(?bool, if (part == divided.of[4]) true else null), private.get("sample.state"));
    }
}

test "what others call of what runs is private there, and has an entrance for them" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    // Each calls the next one: the third calls the fourth, and does not run.
    const text = try (samples.Sample{}).text(arena);
    const names = (try Divided.init(arena, text, .{})).names;
    const runs = try setOf(arena, &.{ names[1], names[3] });
    const divided: Divided = try .init(arena, text, .{ .runs = &runs, .keeps_private = true, .constants = 1 });
    try expectFirst(&.{ 1, 3 }, &divided);
    for ([_]usize{ 1, 3 }) |place| {
        try testing.expectEqual(@as(?bool, true), divided.private[0].get(names[place]));
        const entrance = try std.mem.concat(arena, u8, &.{ names[place], split.of_entrance });
        for (&divided.private, 0..) |*private, part| try testing.expectEqual(@as(?bool, if (part == 0) false else null), private.get(entrance));
    }
    // The sixth calls one that the file only declares. Where that comes to the link beside the first part, it has an
    // entrance there too.
    const with_linked: Divided = try .init(arena, text, .{ .runs = &runs, .keeps_private = true, .constants = 1, .linked = "else" });
    for ([_]*const Divided{ &divided, &with_linked }, [_]?bool{ null, false }) |of, is| for (&of.private, 0..) |*private, part|
        try testing.expectEqual(if (part == 0) is else null, private.get("elsewhere" ++ split.of_entrance));
    // One of another part has none, and the link sees it.
    try testing.expectEqual(@as(?bool, false), divided.private[divided.of[2]].get(names[2]));
    // Nor has one whose address something has: here another name, and a table of its blocks.
    const given = try setOf(arena, &.{ names[2], names[6] });
    const called = try (samples.Sample{ .calls = .{ 6, 2, 3, 4, 5, 6, 7, 1 } }).text(arena);
    const as_before: Divided = try .init(arena, called, .{ .runs = &given, .keeps_private = true, .constants = 1 });
    try expectFirst(&.{ 2, 6 }, &as_before);
    for ([_]usize{ 2, 6 }) |place| {
        try testing.expectEqual(@as(?bool, false), as_before.private[0].get(names[place]));
        try testing.expectEqual(@as(?bool, null), as_before.private[0].get(try std.mem.concat(arena, u8, &.{ names[place], split.of_entrance })));
    }
}

test "LLVM is told to make each entrance small where it optimizes a release once" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const text = try (samples.Sample{}).text(arena);
    const names = (try Divided.init(arena, text, .{})).names;
    const runs = try setOf(arena, &.{ names[1], names[3] });
    for ([_]bool{ false, true }) |small| {
        var splitter: split.Splitter = try .init(arena, try bitstream.padded(arena, text), count, .{ .runs = &runs, .keeps_private = true, .constants = 1, .once = small });
        for (0..count) |number| {
            _ = try splitter.part(@intCast(number));
            var list: std.Io.Writer.Allocating = .init(arena);
            try splitter.writeToCopy(&list.writer);
            const told = list.written();
            try testing.expectEqual(@as(usize, if (small and number == 0) 2 else 0), std.mem.count(u8, told, ",minsize\n"));
            if (small and number == 0) for ([_]usize{ 1, 3 }) |place| {
                try testing.expect(std.mem.indexOf(u8, told, try std.mem.concat(arena, u8, &.{ names[place], split.of_entrance, ",minsize\n" })) != null);
            };
        }
    }
}

test "where LLVM optimizes a release once, what runs stands in front of what came to it" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    // Each calls the next one, so all after the one that runs come to it.
    const text = try (samples.Sample{}).text(arena);
    const names = (try Divided.init(arena, text, .{})).names;
    for (names) |name| {
        const runs = try setOf(arena, &.{name});
        for ([_]bool{ false, true }) |once| {
            const divided: Divided = try .init(arena, text, .{ .runs = &runs, .follows = true, .keeps_private = true, .constants = 1, .once = once });
            var functions: std.ArrayList([]const u8) = .empty;
            for (divided.private[0].keys()) |is| for (names) |one| if (std.mem.eql(u8, is, one)) try functions.append(arena, is);
            if (once) try testing.expectEqualStrings(name, functions.items[0]);
            // The others by their names, and without `once` all of them.
            const sorted = functions.items[@intFromBool(once)..];
            try testing.expect(std.sort.isSorted([]const u8, sorted, {}, struct {
                fn before(_: void, a: []const u8, b: []const u8) bool {
                    return std.mem.lessThan(u8, a, b);
                }
            }.before));
        }
    }
}

test "a small function of what runs is there once more in each part that calls it, and private in all of them" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    // Each calls the next one, so the third calls one that runs, and the last of those one that does not.
    const text = try (samples.Sample{}).text(arena);
    const names = (try Divided.init(arena, text, .{})).names;
    const runs = try setOf(arena, &.{ names[3], names[4], names[5] });
    const divided: Divided = try .init(arena, text, .{ .runs = &runs, .keeps_private = true, .constants = 1, .copies = 1000 });
    try expectFirst(&.{ 3, 4, 5 }, &divided);
    for (&divided.private, 0..) |*private, part| for ([_]usize{ 3, 4, 5 }) |place| {
        try testing.expectEqual(@as(?bool, if (part == 0 or part == divided.of[2]) true else null), private.get(names[place]));
        try testing.expectEqual(@as(?bool, null), private.get(try std.mem.concat(arena, u8, &.{ names[place], split.of_entrance })));
    };
    // A larger one has an entrance.
    const with_bound: Divided = try .init(arena, text, .{ .runs = &runs, .keeps_private = true, .constants = 1, .copies = 1 });
    try testing.expectEqual(@as(?bool, false), with_bound.private[0].get(try std.mem.concat(arena, u8, &.{ names[3], split.of_entrance })));
    // Whatever is another in the copy is found, and so is one of what nobody said is there twice.
    const padded = try bitstream.padded(arena, text);
    var splitter: split.Splitter = try .init(arena, padded, count, .{ .runs = &runs, .keeps_private = true, .constants = 1, .copies = 1000 });
    const with_copy = divided.of[2];
    try findAnyChange(arena, &splitter, padded, with_copy, try splitter.part(with_copy));
    var checker: check.Checker = .init(testing.allocator, padded, try splitter.namesOfAll(), splitter.alike);
    defer checker.deinit();
    checker.to_copy = splitter.lent;
    checker.visible = splitter.visible;
    checker.entered = splitter.entered;
    checker.copies = splitter.copies;
    // One whose address something has may not be there twice: here the seventh, by the table of its blocks.
    for (splitter.named.items, 0..) |n, value| if (n.kind == .function and std.mem.eql(u8, splitter.nameOf(value), names[6])) {
        splitter.copies[value] = true;
    };
    for (0..count) |number| if (try checker.next(try splitter.part(@intCast(number)))) |_| return;
    try testing.expect(checker.end() != null);
}

test "a small function of what runs is not there twice where that gave another one a caller outside the first part" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    // The first calls the second, that calls the third, and nothing else does; the third may not be there twice.
    const text = try (samples.Sample{}).text(arena);
    const names = (try Divided.init(arena, text, .{})).names;
    const runs = try setOf(arena, &.{ names[1], names[2], names[3] });
    const divided: Divided = try .init(arena, text, .{ .runs = &runs, .keeps_private = true, .constants = 1, .copies = 1000 });
    try expectFirst(&.{ 1, 2, 3 }, &divided);
    for (&divided.private, 0..) |*private, part| {
        try testing.expectEqual(@as(?bool, if (part == 0) true else null), private.get(names[1]));
        try testing.expectEqual(@as(?bool, if (part == 0) false else null), private.get(try std.mem.concat(arena, u8, &.{ names[1], split.of_entrance })));
        // LLVM sees the one caller that it has in the whole program.
        try testing.expectEqual(@as(?bool, if (part == 0) true else null), private.get(names[2]));
    }
    // Where another part calls it anyhow, the second is there twice.
    const called = try (samples.Sample{ .calls = .{ 1, 2, 3, 4, 5, 6, 7, 2 } }).text(arena);
    const asked: Divided = try .init(arena, called, .{ .runs = &runs, .keeps_private = true, .constants = 1, .copies = 1000 });
    try testing.expectEqual(@as(?bool, true), asked.private[asked.of[0]].get(names[1]));
    try testing.expectEqual(@as(?bool, null), asked.private[0].get(try std.mem.concat(arena, u8, &.{ names[1], split.of_entrance })));
}

test "an entrance that is another than its function's is found, whichever number of it is" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const padded = try bitstream.padded(arena, try (samples.Sample{}).text(arena));
    const names = (try Divided.init(arena, padded[0 .. padded.len - bitstream.padding], .{})).names;
    const runs = try setOf(arena, &.{ names[1], names[3] });
    var splitter: split.Splitter = try .init(arena, padded, count, .{ .runs = &runs, .keeps_private = true, .constants = 1, .linked = "elsewhere" });
    // The first part has three of them, and another one the declaration of one.
    const sixth = for (splitter.named.items, 0..) |n, value| {
        if (n.kind == .function and std.mem.eql(u8, splitter.nameOf(value), names[5])) break n.part;
    } else unreachable;
    for ([_]u32{ 0, sixth }, [_]usize{ 3, 0 }) |number, entrances| {
        const part = try splitter.part(number);
        try testing.expectEqual(entrances, part.entrances.len);
        try findAnyChange(arena, &splitter, padded, number, part);
    }
    // And one that nobody said is there.
    var checker: check.Checker = .init(testing.allocator, padded, try splitter.namesOfAll(), splitter.alike);
    defer checker.deinit();
    checker.to_copy = splitter.lent;
    checker.visible = splitter.visible;
    try testing.expect(try checker.next(try splitter.part(0)) != null);
}

test "where no part says the length of another's array, another number in the part is found as ever" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const padded = try bitstream.padded(arena, try (samples.Sample{ .known = 1_234_567 }).text(arena));
    var choice: split.Choice = .ofKept(&.{});
    choice.constants = 0;
    var splitter: split.Splitter = try .init(arena, padded, count, choice);
    const without = without: {
        for (0..count) |number| {
            const part = try splitter.part(@intCast(number));
            for (part.types) |of| if (of >= splitter.types.at.items.len) break :without number;
        }
        return error.NoneHasOne;
    };
    try findAnyChange(arena, &splitter, padded, @intCast(without), try splitter.part(@intCast(without)));
}

/// The checker finds it whichever number of the part is another.
fn findAnyChange(arena: Allocator, splitter: *const split.Splitter, padded: []const u8, number: u32, part: check.Part) !void {
    const own = try bitstream.padded(arena, part.text);
    var one: std.heap.ArenaAllocator = .init(testing.allocator);
    defer one.deinit();
    var target: usize = 0;
    while (true) : (target += 1) {
        _ = one.reset(.retain_capacity);
        var changed: samples.Changed = .{ .arena = one.allocator(), .reader = .{ .bytes = own }, .writer = .{ .gpa = one.allocator() }, .target = target };
        var is = part;
        is.text = try changed.text() orelse break;
        var checker: check.Checker = .init(testing.allocator, padded, try splitter.namesOfAll(), splitter.alike);
        defer checker.deinit();
        checker.to_copy = splitter.lent;
        checker.visible = splitter.visible;
        checker.entered = splitter.entered;
        checker.copies = splitter.copies;
        try testing.expectEqual(@as(?check.Fault, null), try checker.read());
        const fault = checker.compare(number, is) catch continue;
        // Where the name of a variable without one is means nothing, and nothing writes the other one: that
        // it is a constant is true.
        const at = changed.at.?;
        if (fault != null or (at.block == split.block.module and at.code == module_code.variable and (at.operand == 1 or at.operand == 1 + split.variable_field.constant))) continue;
        std.debug.print("not found: block {d}, record {d}, operand {d}\n", .{ at.block, at.code, at.operand });
        return error.NothingFound;
    }
    try testing.expect(target > 200);
}

test "each part of a release that names a constant has its value, however large it is" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const text = try (samples.Sample{ .known = 1_234_567 }).text(arena);
    const names = (try Divided.init(arena, text, .{})).names;
    const runs = try setOf(arena, &.{names[1]});
    var splitter: split.Splitter = try .init(arena, try bitstream.padded(arena, text), count, .ofRelease(&.{}, &runs, null));
    var borrows: usize = 0;
    for (0..count) |number| for ([_][]const u8{ "sample.table", "sample.known" }) |name| {
        const part = try splitter.part(@intCast(number));
        const is = try samples.variableOf(arena, part.text, name) orelse continue;
        try testing.expect(is.has_value);
        // Every function of the sample reads both, and the first part has them itself.
        try testing.expectEqual(number != 0, is.linkage == split.linkage.available_externally);
        borrows += @intFromBool(number != 0);
    };
    try testing.expect(borrows > 1);
}

test "what a function that runs hands an address of its own stack to read there comes with it, however large" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const text = try bitstream.padded(arena, try (samples.Sample{ .hands = true }).text(arena));
    const runs = try setOf(arena, &.{"sample2.f"});
    for ([_]usize{ 0, std.math.maxInt(usize) }) |words| {
        var splitter: split.Splitter = try .init(arena, text, count, .{ .runs = &runs, .follows = true, .follows_what_runs = 1, .follows_stack = words, .keeps_private = true, .constants = 1 });
        var checker: check.Checker = .init(testing.allocator, text, try splitter.namesOfAll(), splitter.alike);
        defer checker.deinit();
        checker.to_copy = splitter.lent;
        checker.visible = splitter.visible;
        checker.entered = splitter.entered;
        checker.copies = splitter.copies;
        for (0..count) |number| try testing.expectEqual(@as(?check.Fault, null), try checker.next(try splitter.part(@intCast(number))));
        try testing.expectEqual(@as(?check.Fault, null), checker.end());
        var met: usize = 0;
        for (splitter.named.items, 0..) |n, value| if (std.mem.cutPrefix(u8, splitter.nameOf(value), "sample.of_")) |what| {
            try testing.expectEqual(words > 0 and std.mem.eql(u8, what, "stack"), n.part == 0);
            met += 1;
        };
        try testing.expectEqual(@as(usize, 3), met);
    }
}
